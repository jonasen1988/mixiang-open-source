// Run manually from the project root with a local JDK 17+ on PATH and
// Android's framework implementation (Robolectric android-all, not sdk stubs).
// ANDROID_ALL_JAR=/path/to/android-all.jar flutter test --no-pub test/android_autofill_interop.dart
// No device, platform keychain, network calls or personal credentials are used.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/vault/vault.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Android reads the Dart vault projection with password and simulated biometric key',
    () async {
      final jar = Platform.environment['ANDROID_ALL_JAR'];
      if (jar == null || !File(jar).existsSync()) {
        fail('Set ANDROID_ALL_JAR to a local Robolectric android-all jar.');
      }
      final temp = await Directory.systemTemp.createTemp(
        'android-autofill-interop-',
      );
      addTearDown(() => temp.delete(recursive: true));
      final classes = await Directory('${temp.path}/classes').create();
      final build = await Process.run('javac', [
        '--release',
        '17',
        '-proc:none',
        '-encoding',
        'UTF-8',
        '-classpath',
        jar,
        '-d',
        classes.path,
        'android/app/src/main/java/org/example/mixiang/AutofillStore.java',
        'test/android_autofill_interop.java',
      ]);
      expect(build.exitCode, 0, reason: build.stderr.toString());

      const android = AndroidVaultServices();
      const provider = MethodChannel('vault/autofill');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      String? deviceKey;
      Uint8List? published;
      messenger.setMockMethodCallHandler(android, (call) async {
        switch (call.method) {
          case 'dataDirectory':
            return '${temp.path}/test-vault';
          case 'biometricAvailable':
            return true;
          case 'biometricSave':
            deviceKey = (call.arguments as Map)['secret'] as String;
            return null;
          case 'biometricClear':
            deviceKey = null;
            return null;
          default:
            fail('Unexpected Android method: ${call.method}');
        }
      });
      messenger.setMockMethodCallHandler(provider, (call) async {
        switch (call.method) {
          case 'publish':
            published = (call.arguments as Map)['snapshot'] as Uint8List;
          case 'clear':
            published = null;
          default:
            fail('Unexpected autofill method: ${call.method}');
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(android, null);
        messenger.setMockMethodCallHandler(provider, null);
      });

      final vault = VaultController(
        channel: android,
        autoFillChannel: provider,
      );
      addTearDown(vault.dispose);
      await vault.initialize();
      // Use the actual AndroidVaultServices KDF, not the abbreviated vault test mock.
      const master = '  Synthetic @utofill test 42!  ';
      await vault.setup(master);
      final platform = VaultPlatform(id: VaultPlatform.newId(), name: '测试服务');
      await vault.savePlatform(platform);
      const site = 'https://login.example.invalid';
      const user = '示例用户@example.invalid';
      const password = 'Demo only !#% 123';
      const label = '测试账户';
      await vault.saveAccount(
        VaultAccount(
          id: VaultAccount.newId(),
          platformId: platform.id,
          website: site,
          username: user,
          password: password,
          label: label,
          notes: 'not part of an autofill credential',
        ),
      );
      final passwordOnly = utf8.decode(published!);
      await vault.setBiometricEnabled(true);
      final biometricEnabled = utf8.decode(published!);
      for (final snapshot in [passwordOnly, biometricEnabled]) {
        for (final personal in [
          master,
          site,
          user,
          password,
          label,
          deviceKey!,
        ]) {
          expect(snapshot, isNot(contains(personal)));
        }
      }

      // Secrets exist only in this synthetic test and the child's stdin.
      final separator = Platform.isWindows ? ';' : ':';
      final check = await Process.start('java', [
        '-classpath',
        '${classes.path}$separator$jar',
        'org.example.mixiang.AndroidAutofillInterop',
      ]);
      final out = check.stdout.transform(utf8.decoder).join();
      final err = check.stderr.transform(utf8.decoder).join();
      check.stdin.add(
        utf8.encode(
          jsonEncode({
            'master': master,
            'deviceKey': deviceKey!,
            'passwordOnly': passwordOnly,
            'biometricEnabled': biometricEnabled,
            'expected': {
              'host': site,
              'username': user,
              'password': password,
              'label': label,
            },
          }),
        ),
      );
      await check.stdin.close();
      expect(await check.exitCode, 0, reason: await err);
      expect((await out).trim(), 'autofill interop OK');
      await vault.setBiometricEnabled(false);
      expect(deviceKey, isNull);
      expect(
        (jsonDecode(utf8.decode(published!)) as Map)['biometric'],
        isFalse,
      );
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
