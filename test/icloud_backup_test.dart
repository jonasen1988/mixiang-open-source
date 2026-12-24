import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/ui/settings.dart';
import 'package:keyfolio/vault/vault.dart';

class _BackupVault extends VaultController {
  _BackupVault({this.offline = false, this.withAssets = false});

  final bool withAssets;
  @override
  List<VaultAccount> get accounts => withAssets
      ? const [
          VaultAccount(
            id: 'a',
            username: 'demo',
            platformId: 'p',
            password: 'private',
          ),
        ]
      : const [];

  final bool offline;
  final calls = <String>[];
  final backups = <VaultBackup>[];

  @override
  bool get unlocked => true;

  void _call(String name) {
    calls.add(name);
    if (offline) {
      throw const VaultException('无法访问 iCloud，请检查 Apple 账户登录状态。');
    }
  }

  @override
  Future<void> createBackup() async {
    _call('create');
    backups.add(VaultBackup('first', DateTime(2026, 1, 2, 10, 30)));
  }

  @override
  Future<List<VaultBackup>> listBackups() async {
    _call('list');
    return backups;
  }

  @override
  Future<VaultBackupContents> previewBackupContents(String id) async {
    _call('preview/$id');
    return (
      platforms: [const VaultPlatform(id: 'p', name: '平台')],
      accounts: [
        VaultAccount(
          id: 'a',
          username: 'demo',
          platformId: 'p',
          assets: [if (withAssets) const VaultAsset(id: 'asset', name: '会员卡')],
        ),
      ],
      notes: [
        VaultNote(
          id: 'n',
          title: '旅行清单',
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
        ),
      ],
      noteFolders: <VaultNoteFolder>[],
    );
  }

  @override
  Future<void> restoreBackup(
    String id, {
    String? accountId,
    String? assetId,
    bool asCopy = false,
    String? noteId,
  }) async {
    _call(
      'restore/$id/${accountId ?? noteId ?? 'all'}${assetId == null ? '' : '/$assetId'}${asCopy ? '/copy' : ''}',
    );
  }
}

Future<void> _show(WidgetTester t, _BackupVault vault) async {
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: VaultSettings(
            vault: vault,
            cloudEnabled: false,
            syncing: false,
            syncMessage: '',
            uploadMessage: '',
            fileDownloadFraction: null,
            lastSync: null,
            onToggleCloud: (v) async {},
            onSync: () async {},
            onRestore: () {},
          ),
        ),
      ),
    ),
  );
}

Future<void> _tap(WidgetTester t, String label) async {
  final control = find.text(label);
  await t.ensureVisible(control);
  await t.tap(control);
  await t.pump();
  await t.pump(const Duration(milliseconds: 350));
}

void main() {
  testWidgets('展开账户单独恢复资产，预览不显示凭据', (t) async {
    final vault = _BackupVault(withAssets: true);
    await _show(t, vault);
    await _tap(t, '创建加密备份');
    await _tap(t, '浏览并恢复备份');
    await _tap(t, '2026年1月2日 10:30');
    await _tap(t, 'demo');
    await _tap(t, '会员卡');
    expect(find.text('仅恢复这项资产？'), findsOneWidget);
    expect(find.textContaining('private'), findsNothing);
    await _tap(t, '恢复为副本');
    expect(vault.calls.last, 'restore/first/a/asset/copy');
  });

  for (final all in [true, false]) {
    testWidgets('iCloud 备份直接创建，按日期选择并确认恢复 all=$all', (t) async {
      final vault = _BackupVault();
      await _show(t, vault);
      await _tap(t, '创建加密备份');
      expect(vault.calls, ['create']);
      expect(find.byType(Dialog), findsNothing);
      await _tap(t, '浏览并恢复备份');
      expect(vault.calls, ['create', 'list']);
      expect(find.text('选择 iCloud 备份'), findsOneWidget);
      await _tap(t, '2026年1月2日 10:30');
      await _tap(t, all ? '恢复整份备份' : 'demo');
      expect(find.text(all ? '将保险箱恢复到这个时间点？' : '恢复此账户？'), findsOneWidget);
      expect(vault.calls.last, 'preview/first');
      await _tap(t, '取消');
      expect(vault.calls.last, 'preview/first');
      await _tap(t, '浏览并恢复备份');
      await _tap(t, '2026年1月2日 10:30');
      await _tap(t, all ? '恢复整份备份' : 'demo');
      await _tap(t, '确认恢复');
      expect(vault.calls.last, 'restore/first/${all ? 'all' : 'a'}');
    });
  }

  testWidgets('可以从备份中只恢复选中的备忘录', (t) async {
    final vault = _BackupVault();
    await _show(t, vault);
    await _tap(t, '创建加密备份');
    await _tap(t, '浏览并恢复备份');
    await _tap(t, '2026年1月2日 10:30');
    await _tap(t, '旅行清单');
    expect(find.text('恢复这篇备忘录？'), findsOneWidget);
    expect(vault.calls.last, 'preview/first');
    await _tap(t, '确认恢复');
    expect(vault.calls.last, 'restore/first/n');
  });

  testWidgets('空目录或者 iCloud 不可用，显示原因', (t) async {
    final vault = _BackupVault();
    await _show(t, vault);
    await _tap(t, '浏览并恢复备份');
    expect(find.textContaining('iCloud 中还没有备份'), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);
    final offline = _BackupVault(offline: true);
    await _show(t, offline);
    for (final action in ['创建加密备份', '浏览并恢复备份']) {
      await _tap(t, action);
      expect(find.textContaining('请检查 Apple 账户登录状态'), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
    }
    expect(offline.calls, ['create', 'list']);
  });
}
