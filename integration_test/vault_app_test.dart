import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:keyfolio/main.dart';
import 'package:keyfolio/vault/vault.dart';

// Exercise the real Apple key derivation bridge while keeping the smoke-test
// vault out of the user's data directory.
class _IsolatedVaultChannel extends MethodChannel {
  _IsolatedVaultChannel(this.path, this.documents) : super('vault/apple');
  final Directory documents;
  final String path;
  final calls = <String>[];
  final snapshots = <String, String>{};
  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    calls.add(method);
    if (method == 'dataDirectory') return path as T;
    if (method == 'navigationDirectory') {
      return (await Directory('$path/DeviceNavigation').create()).path as T;
    }
    if (method == 'readAiPersonalKey') return null;
    if (method == 'deviceList') {
      return <String, String>{'id': path, 'label': '测试设备', 'value': ''} as T;
    }
    if (method == 'cloudCapabilities') {
      return <String, dynamic>{'documents': true} as T;
    }
    if (method == 'documentFolderStatus') {
      return <String, dynamic>{
            'isCloud': true,
            'uploaded': true,
            'identity': 'test-device-identity',
          }
          as T;
    }
    if (method == 'documentDownloadStatus') {
      final count = await documents.exists()
          ? await documents.list().length
          : 0;
      return <String, dynamic>{
            'total': count,
            'ready': count,
            'discovering': false,
            'downloading': 0,
          }
          as T;
    }
    if (method == 'documentChanges') {
      final keys = await documents
          .list()
          .where((file) => file is File)
          .map((file) => file.uri.pathSegments.last)
          .toList();
      keys.sort();
      final stamp = keys.join('/');
      return <String, dynamic>{
            'stamp': stamp,
            if (arguments['previous'] != stamp) 'keys': keys,
          }
          as T;
    }
    if (method == 'documentFolderRead') {
      if (!await documents.exists()) return <String, String>{} as T;
      final contents = <String, String>{};
      await for (final entry in documents.list()) {
        if (entry is File) {
          contents[entry.uri.pathSegments.last] = await entry.readAsString();
        }
      }
      return contents as T;
    }
    if (method == 'documentFolderWrite') {
      await documents.create(recursive: true);
      final entries = (arguments['entries'] as Map).cast<String, String>();
      for (final entry in entries.entries) {
        await File(
          '${documents.path}/${entry.key}',
        ).writeAsString(entry.value, flush: true);
      }
      return null;
    }
    if (method == 'backupWrite') {
      final id = 'backup-${snapshots.length + 1}';
      snapshots[id] = arguments['payload'] as String;
      return {'id': id, 'createdAt': '2026-01-01T01:00:00Z'} as T;
    }
    if (method == 'backupList') {
      return [
            for (final id in snapshots.keys)
              {'id': id, 'createdAt': '2026-01-01T01:00:00Z'},
          ]
          as T;
    }
    if (method == 'backupRead') return snapshots[arguments['id']] as T?;
    if (method == 'derivePasswordKey') {
      return super.invokeMethod<T>(method, arguments);
    }
    throw UnsupportedError('未预期的 Apple 方法 $method');
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    // This data-flow smoke test addresses widgets by key and text. Keep native
    // accessibility clients from attaching partway through its app lifecycle.
    binding.platformDispatcher.semanticsEnabledTestValue = false;
  });
  tearDownAll(binding.platformDispatcher.clearSemanticsEnabledTestValue);
  testWidgets('创建、编辑、解锁与删除账户', (tester) async {
    // Only the app under development owns notifications for its bundle ID.
    // Keep its pending reminders intact when conducting a test in a separate vault.
    const reminders = MethodChannel('vault/accounts');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(reminders, (_) async => 'authorized');
    addTearDown(() => messenger.setMockMethodCallHandler(reminders, null));
    final dir = await Directory.systemTemp.createTemp('vault-smoke-');
    addTearDown(() => dir.delete(recursive: true));
    final documents = await Directory('${dir.path}/documents').create();
    final channel = _IsolatedVaultChannel(dir.path, documents);
    final vault = VaultController(channel: channel);
    const passphrase = 'only-a-demo-passphrase';
    await tester.pumpWidget(KeyfolioApp(vault: vault));
    Future<void> untilVisible(Finder finder) async {
      for (var i = 0; i < 140; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (finder.evaluate().isNotEmpty) return;
      }
      fail('控件未出现: $finder');
    }

    await untilVisible(find.text('创建个人保险箱'));
    final master = find.byType(TextField).first;
    await tester.enterText(master, '含中文的测试密码');
    await tester.pump();
    expect(tester.widget<TextField>(master).controller!.text, isEmpty);
    await tester.enterText(find.byType(TextField).at(0), passphrase);
    await tester.enterText(find.byType(TextField).at(1), passphrase);
    await tester.ensureVisible(find.text('创建保险箱'));
    await tester.tap(find.text('创建保险箱'));
    await untilVisible(find.text('我已保存，打开保险箱'));
    await tester.tap(find.text('我已保存，打开保险箱'));
    await untilVisible(find.text('添加平台'));
    expect(find.text('添加账户'), findsNothing);
    Finder keyed(String value) => find.byKey(ValueKey(value));
    Future<void> tap(Finder field) async {
      await untilVisible(field);
      await tester.ensureVisible(field);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(field);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
    }

    Future<void> enter(Finder field, String value) async {
      await tester.ensureVisible(field);
      await tester.enterText(field, value);
      await tester.pumpAndSettle();
    }

    await tap(keyed('add-platform'));
    await enter(keyed('platform-name'), '测试平台');
    await tap(keyed('save-platform'));
    await untilVisible(find.text('测试平台'));
    expect(find.text('0 个账户'), findsOneWidget);
    expect(find.text('聊天'), findsNothing);
    expect(vault.platforms.single.name, '测试平台');
    await tap(keyed('add-account'));
    await enter(keyed('account-username'), 'demo@example.invalid');
    await enter(keyed('account-password'), 'example-account-password');
    await tap(keyed('account-add-totp'));
    final setupKey = find.widgetWithText(TextField, '设置密钥或 otpauth 链接');
    await enter(setupKey, 'JBSWY3DPEHPK3PXP');
    await tap(find.text('确认密钥'));
    Future<void> addAsset(String value) async {
      await tap(keyed('account-add-asset'));
      await enter(find.widgetWithText(TextFormField, '资产名称').last, value);
    }

    await addAsset('测试许可证');
    await addAsset('测试会员');
    await tap(keyed('account-save'));
    await untilVisible(find.text('demo@example.invalid'));
    await tap(keyed('add-account'));
    await enter(keyed('account-username'), 'second@example.invalid');
    await tap(keyed('account-add-totp'));
    await enter(setupKey, 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ');
    await tap(find.text('确认密钥'));
    await addAsset('测试域名');
    await tap(keyed('account-save'));
    await untilVisible(find.text('second@example.invalid'));
    final first = vault.accounts.singleWhere(
      (a) => a.username == 'demo@example.invalid',
    );
    final second = vault.accounts.singleWhere(
      (a) => a.username == 'second@example.invalid',
    );
    expect(first.platformId, second.platformId);
    expect(first.otpauthUri, isNot(equals(second.otpauthUri)));
    expect(first.assets.map((a) => a.name), ['测试许可证', '测试会员']);
    expect(second.assets.single.name, '测试域名');
    final raw = await File('${dir.path}/vault-v1.json').readAsString();
    expect(raw.contains('example-account-password'), isFalse);
    expect(raw.contains('demo@example.invalid'), isFalse);
    expect(raw.contains('测试许可证'), isFalse);
    await tap(find.text('备忘录').first);
    await tap(keyed('note-new'));
    await enter(keyed('note-title'), '出行清单');
    await tester.enterText(keyed('note-body'), '带上充电器和雨伞');
    await tester.pump();
    final lock = find.text('锁定保险箱');
    if (lock.evaluate().isNotEmpty) {
      await tester.tap(lock);
    } else {
      await tester.tap(find.byTooltip('锁定保险箱'));
    }
    await untilVisible(find.text('解锁保险箱'));
    expect(vault.notes, isEmpty);
    await tester.enterText(find.byType(TextField).first, passphrase);
    await tester.tap(find.text('解锁'));
    await untilVisible(keyed('note-body'));
    expect(vault.accounts.length, 2);
    expect(vault.notes.single.body, '带上充电器和雨伞');
    expect(
      await File('${dir.path}/vault-v1.json').readAsString(),
      isNot(contains('带上充电器和雨伞')),
    );
    await tester.tap(find.text('设置').last);
    await tap(keyed('icloud-sync-toggle'));
    await untilVisible(find.textContaining('已确认上传'));
    expect(find.byType(Dialog), findsNothing);
    for (final label in [
      'iCloud 云盘文件夹',
      '更改同步位置',
      '更多同步方式',
      'CloudKit 私有数据库',
    ]) {
      expect(find.text(label), findsNothing);
    }
    expect(
      channel.calls,
      containsAll(['documentFolderRead', 'documentFolderWrite']),
    );
    expect(channel.calls, isNot(contains('folderSelect')));
    expect(channel.calls, isNot(contains('cloudAccount')));
    final peerDir = await Directory('${dir.path}/peer').create();
    final peer = VaultController(
      channel: _IsolatedVaultChannel(peerDir.path, documents),
    );
    await peer.initialize();
    await peer.bootstrapFromDocuments();
    await peer.unlock(passphrase);
    expect(peer.notes.single.title, '出行清单');
    expect(peer.notes.single.body, '带上充电器和雨伞');
    final restored = peer.accounts.singleWhere((a) => a.id == first.id);
    expect(restored.password, 'example-account-password');
    expect(restored.assets.map((a) => a.name), ['测试许可证', '测试会员']);
    expect(peer.platforms.single.id, restored.platformId);
    expect(
      peer.accounts.singleWhere((a) => a.id == second.id).assets.single.name,
      '测试域名',
    );
    expect(restored.otpauthUri, first.otpauthUri);
    final peerPlatform = VaultPlatform(
      id: VaultPlatform.newId(),
      name: '来自另一台设备',
    );
    await peer.savePlatform(peerPlatform);
    await peer.syncDocuments();
    await tap(keyed('icloud-sync-now'));
    peer.lock();
    peer.dispose();

    await tap(find.text('我的平台').last);
    await untilVisible(find.text(peerPlatform.name));
    expect(vault.platforms.map((p) => p.id), contains(peerPlatform.id));
    await untilVisible(find.text('测试平台'));
    // Switching tabs keeps the previously expanded platform open.
    await tap(find.text('demo@example.invalid'));
    await untilVisible(find.text('账户详情'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('编辑账户'));
    await untilVisible(find.text('编辑账户'));
    await tester.pumpAndSettle();
    await enter(keyed('account-label'), '个人号');
    await tester.tap(find.text('保存').first);
    await untilVisible(find.text('账户详情'));
    await tester.pumpAndSettle();
    expect(vault.accounts.singleWhere((a) => a.id == first.id).label, '个人号');
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除账户'));
    await untilVisible(find.text('删除这个账户？'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '删除账户'));
    await untilVisible(find.text('second@example.invalid'));
    await tester.pumpAndSettle();
    expect(vault.accounts.single.id, second.id);
    await tester.tap(find.text('设置').last);
    await tap(find.text('创建加密备份'));
    await untilVisible(find.text('已创建 iCloud 加密备份'));
    expect(channel.snapshots.values.single, isNot(contains(second.username)));
    await vault.deleteAccount(second.id);
    await tap(find.text('浏览并恢复备份'));
    await untilVisible(find.text('选择 iCloud 备份'));
    await tap(find.byIcon(Icons.history));
    await tap(find.textContaining(second.username));
    await untilVisible(find.text('恢复此账户？'));
    expect(vault.accounts, isEmpty);
    await tap(find.text('确认恢复'));
    await untilVisible(find.text('已恢复备份中的记录'));
    expect(vault.accounts.single.id, second.id);
    expect(vault.accounts.single.assets.single.id, second.assets.single.id);
    expect(
      channel.calls,
      containsAllInOrder(['backupWrite', 'backupList', 'backupRead']),
    );
    expect(channel.calls, isNot(contains('backupExport')));
    expect(channel.calls, isNot(contains('backupPick')));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    vault.lock();
    vault.dispose();
  }, semanticsEnabled: false);
}
