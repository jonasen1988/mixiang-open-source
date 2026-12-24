import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/vault/vault.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Windows derives the 32-byte PBKDF2-SHA256 key used by Apple', () async {
    final key = await const WindowsVaultServices()
        .invokeMethod<String>('derivePasswordKey', {
          'password': 'Mix!123',
          'salt': base64.encode(List.generate(16, (i) => i)),
          'iterations': 600000,
        });
    expect(key, 'Eo91vG5IQvXBPXzU5VKV/EHfdrrRU8QQ2HlQzxWD7fY=');
  });

  test(
    'Windows reopens the existing encrypted vault and navigation state',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'mixiang-vault-test-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final bridge = WindowsVaultServices(dataDirectory: directory);
      final first = VaultController(channel: bridge);
      addTearDown(first.dispose);
      await first.initialize();
      expect(first.hasVault, isFalse);
      await first.setup('Test_Secret');
      final platform = VaultPlatform(id: VaultPlatform.newId(), name: '私有平台');
      final another = VaultPlatform(id: VaultPlatform.newId(), name: '第二个平台');
      await Future.wait([
        first.savePlatform(platform),
        first.savePlatform(another),
      ]);
      await first.saveAccount(
        VaultAccount(
          id: VaultAccount.newId(),
          platformId: platform.id,
          username: 'private@example.test',
          password: 'account_secret',
        ),
      );
      await first.persistNavigation({'location': 'confidential_route'});
      first.lock();
      expect(first.unlocked, isFalse);
      for (final file
          in directory.listSync(recursive: true).whereType<File>()) {
        final contents = await file.readAsString();
        for (final secret in [
          '私有平台',
          'Test_Secret',
          'private@example.test',
          'account_secret',
          'confidential_route',
        ]) {
          expect(contents, isNot(contains(secret)));
        }
      }

      // An interrupted write leaves the last committed vault usable.
      await File.fromUri(
        directory.uri.resolve('vault-v1.json.tmp'),
      ).writeAsString('{');
      final reopened = VaultController(channel: bridge);
      addTearDown(reopened.dispose);
      await reopened.initialize();
      expect(reopened.unlocked, isFalse);
      await expectLater(
        reopened.unlock('wrong'),
        throwsA(isA<VaultException>()),
      );
      await reopened.unlock('Test_Secret');
      expect(reopened.accounts.single.password, 'account_secret');
      expect(reopened.platforms, hasLength(2));
      expect(await reopened.consumeNavigation(), {
        'location': 'confidential_route',
      });
      expect(await reopened.cloudCapabilities(), (
        cloudKit: false,
        documents: false,
      ));
      expect(await reopened.applyPersonalAiConfig(), isFalse);
      expect(await reopened.documentsDownloadStatus(), (
        total: 0,
        ready: 0,
        discovering: false,
        downloading: 0,
      ));

      const picker = MethodChannel('vault/windows-files');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      String? snapshot;
      messenger.setMockMethodCallHandler(picker, (call) async {
        if (call.method == 'backupExport') {
          snapshot = (call.arguments as Map)['payload'] as String;
          return true;
        }
        expect(call.method, 'backupPick');
        return snapshot;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(picker, null));
      expect(await reopened.exportBackupFile(), isTrue);
      expect(snapshot, isNot(contains('account_secret')));
      final restored = VaultController(
        channel: WindowsVaultServices(
          dataDirectory: Directory.fromUri(directory.uri.resolve('restored/')),
        ),
      );
      addTearDown(restored.dispose);
      await restored.initialize();
      await restored.bootstrapFromBackup((await restored.pickBackupFile())!);
      await restored.unlock('Test_Secret');
      expect(restored.accounts.single.password, 'account_secret');
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
