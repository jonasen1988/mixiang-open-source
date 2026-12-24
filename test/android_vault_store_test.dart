import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/vault/vault.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const bridge = AndroidVaultServices();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(bridge, null));

  test(
    'Android releases the picker gate after cancel or platform error',
    () async {
      final picked = Completer<String?>();
      messenger.setMockMethodCallHandler(bridge, (call) async {
        if (call.method == 'backupPick') return picked.future;
        throw PlatformException(code: 'file_picker');
      });
      final opening = bridge.invokeMethod<String>('backupPick');
      expect(AndroidVaultServices.pickingBackup, isTrue);
      await expectLater(
        bridge.invokeMethod<bool>('backupExport'),
        throwsA(isA<VaultException>()),
      );
      picked.complete(null);
      expect(await opening, isNull);
      expect(AndroidVaultServices.pickingBackup, isFalse);
      await expectLater(
        bridge.invokeMethod<bool>('backupExport'),
        throwsA(isA<PlatformException>()),
      );
      expect(AndroidVaultServices.pickingBackup, isFalse);
    },
  );

  test(
    'Android opens a local vault and exports a portable encrypted backup',
    () async {
      final root = await Directory.systemTemp.createTemp('mixiang-android-');
      addTearDown(() => root.delete(recursive: true));
      String? key;
      String? backup;
      messenger.setMockMethodCallHandler(bridge, (call) async {
        switch (call.method) {
          case 'dataDirectory':
            return root.path;
          case 'navigationDirectory':
            return (await Directory(
              '${root.path}/DeviceNavigation',
            ).create()).path;
          case 'passwordlessSave':
            key = call.arguments['key'] as String;
            expect(base64.decode(key!), hasLength(32));
            return null;
          case 'passwordlessRead':
            return key;
          case 'passwordlessClear':
            key = null;
            return null;
          case 'backupExport':
            backup = call.arguments['payload'] as String;
            return true;
          default:
            fail('Unexpected Android operation ${call.method}');
        }
      });
      const master = 'android-test-master';
      final phone = VaultController(channel: bridge);
      addTearDown(phone.dispose);
      await phone.initialize();
      expect(await phone.cloudCapabilities(), (
        cloudKit: false,
        documents: false,
      ));
      expect(await phone.applyPersonalAiConfig(), isFalse);
      final recovery = await phone.setup(master);
      final platform = VaultPlatform(id: VaultPlatform.newId(), name: '本机测试平台');
      await phone.savePlatform(platform);
      await phone.persistNavigation({'location': 'secret-android-location'});
      await phone.enablePasswordless(master);
      expect(phone.passwordlessEnabled, isTrue);
      expect(await phone.exportBackupFile(), isTrue);
      expect(backup, isNotNull);
      for (final data in [
        backup!,
        await File('${root.path}/vault-v1.json').readAsString(),
      ]) {
        for (final secret in [
          master,
          recovery,
          key!,
          platform.name,
          'secret-android-location',
        ]) {
          expect(data, isNot(contains(secret)));
        }
      }
      phone.lock();
      final reopened = VaultController(channel: bridge);
      addTearDown(reopened.dispose);
      await reopened.initialize();
      await reopened.unlockPasswordless();
      expect(await reopened.consumeNavigation(), {
        'location': 'secret-android-location',
      });
      expect(reopened.platforms.single.name, platform.name);
      await reopened.disablePasswordless();
      expect(key, isNull);

      const files = MethodChannel('vault/windows-files');
      messenger.setMockMethodCallHandler(files, (call) async {
        expect(call.method, 'backupPick');
        return backup;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(files, null));
      final peer = VaultController(
        channel: WindowsVaultServices(
          dataDirectory: Directory('${root.path}/restored'),
        ),
      );
      addTearDown(peer.dispose);
      await peer.initialize();
      await peer.bootstrapFromBackup((await peer.pickBackupFile())!);
      await peer.unlock(master);
      expect(peer.platforms.single.id, platform.id);
      expect(peer.passwordlessEnabled, isFalse);
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
