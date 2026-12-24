import 'package:flutter/material.dart';
import '../vault/vault.dart';
import 'qiniu_config.dart';
import 'style.dart';
import 'l10n.dart';

enum BackupLocation {
  iCloud('iCloud'),
  qiniu('七牛云'),
  file('本机'),
  restorePoint('恢复前快照');

  const BackupLocation(this.label);
  final String label;
}

Future<String?> chooseVaultBackup(
  BuildContext context,
  VaultController vault, {
  BackupLocation location = BackupLocation.iCloud,
  bool Function()? active,
  ValueChanged<String>? progress,
  Future<bool> Function({required bool onlyIfMissing})? qiniuConnection,
}) async {
  bool current() => context.mounted && active?.call() != false;
  if (location == BackupLocation.restorePoint) {
    return current() ? vault.restorePointId : null;
  }
  if (location == BackupLocation.file) {
    if (!current()) return null;
    final id = await vault.pickBackupFile();
    return current() ? id : null;
  }
  final qiniu = location == BackupLocation.qiniu;
  var editConfig = false;
  while (true) {
    if (!context.mounted || active?.call() == false) return null;
    if (qiniu) {
      final ready = qiniuConnection != null
          ? await qiniuConnection(onlyIfMissing: !editConfig)
          : await configureQiniuBackup(
              context,
              vault,
              onlyIfMissing: !editConfig,
              active: active,
            );
      if (!ready) return null;
    }
    if (!context.mounted || !current()) return null;
    List<VaultBackup> backups;
    try {
      progress?.call('正在读取${location.label}备份列表…');
      backups = qiniu
          ? await vault.listQiniuBackups()
          : await vault.listBackups();
      if (backups.isEmpty) {
        throw VaultException('${location.label} 中还没有备份。请先在已有保险箱的设备上创建加密备份。');
      }
    } catch (e) {
      if (!qiniu) rethrow;
      if (!context.mounted || !current()) return null;
      progress?.call('');
      final choice = await showDialog<String>(
        context: context,
        useRootNavigator: false,
        builder: (ctx) => AlertDialog(
          title: const Text('无法读取七牛云备份'),
          content: Text(e is VaultException ? e.toString() : '请检查网络和七牛云连接设置。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('返回'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'edit'),
              child: const Text('连接设置'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'retry'),
              child: const Text('重试'),
            ),
          ],
        ),
      );
      if (choice == null) return null;
      editConfig = choice == 'edit';
      continue;
    }
    if (!context.mounted || !current()) return null;
    progress?.call('');
    final choice = await showDialog<({String? id})>(
      context: context,
      useRootNavigator: false,
      builder: (ctx) => SimpleDialog(
        title: Text(qiniu ? '选择七牛云备份' : '选择 iCloud 备份'),
        children: [
          for (final b in backups)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, (id: b.id)),
              child: ListTile(
                leading: const Icon(Icons.history),
                title: Text(shortDate(b.createdAt, includeTime: true)),
                subtitle: b.notice == null ? null : Text(b.notice!),
              ),
            ),
          if (qiniu)
            TextButton(
              onPressed: () => Navigator.pop(ctx, (id: null)),
              child: const Text('更换七牛云连接'),
            ),
        ],
      ),
    );
    if (choice == null || choice.id != null) return choice?.id;
    editConfig = true;
  }
}

enum _RestoreMode { replace, copy }

String _backupDifference(
  VaultController vault,
  VaultBackupContents snapshot,
  String? accountId,
  String? assetId,
  String? noteId,
) {
  if (noteId != null) {
    return vault.notes.any((n) => n.id == noteId)
        ? tr(
            '本机已有这篇备忘录，可恢复为副本以保留两份。',
            'This note exists. Use Restore as copy to keep both versions.',
          )
        : tr('将新增一篇备忘录。', 'One note will be added.');
  }
  if (accountId == null) {
    Set<String> contents(
      List<VaultPlatform> platforms,
      List<VaultAccount> accounts,
      List<VaultNote> notes,
    ) => {
      for (final p in platforms) p.id,
      for (final a in accounts) ...[
        a.id,
        for (final asset in a.assets) '${a.id}/${asset.id}',
      ],
      for (final note in notes) note.id,
    };
    final here = contents(vault.platforms, vault.accounts, vault.notes);
    final there = contents(
      snapshot.platforms,
      snapshot.accounts,
      snapshot.notes,
    );
    final additions = there.difference(here).length;
    final removals = here.difference(there).length;
    return tr(
      '平台、账户、资产和备忘录合计新增 $additions 项、移除 $removals 项。',
      'Across platforms, accounts, assets and notes, $additions will be added and $removals removed.',
    );
  }
  final current = vault.accounts.where((a) => a.id == accountId).firstOrNull;
  if (current == null) return tr('将新增一个账户。', 'One account will be added.');
  final backup = snapshot.accounts.firstWhere((a) => a.id == accountId);
  final local = {for (final a in current.assets) a.id: a};
  if (assetId != null) {
    final asset = backup.assets.firstWhere((a) => a.id == assetId);
    final existing = local[assetId];
    if (existing == null) {
      return tr('将找回「${asset.name}」。', 'Recover “${asset.name}”.');
    }
    final changes = [
      if (asset.name != existing.name) tr('名称', 'name'),
      if (asset.notes != existing.notes) tr('备注', 'notes'),
      if (asset.memoId != existing.memoId) tr('关联备忘录', 'linked note'),
      if (asset.expiresAt != existing.expiresAt ||
          asset.expiryDateOnly != existing.expiryDateOnly)
        tr('到期时间', 'expiry'),
      if (asset.advanceReminder != existing.advanceReminder)
        tr('提醒', 'reminders'),
    ];
    return [
      tr('将更新「${existing.name}」。', 'Update “${existing.name}”.'),
      if (changes.isNotEmpty) changes.join(tr('、', ', ')),
    ].join(' ');
  }
  final ids = backup.assets.map((a) => a.id).toSet();
  final additions = ids.difference(local.keys.toSet()).length;
  final removals = local.keys.toSet().difference(ids).length;
  return [
    if (current.password != backup.password)
      tr('密码将更改', 'Password will change'),
    if (current.otpauthUri != backup.otpauthUri)
      tr('2FA 将更改', '2FA will change'),
    if (current.loginAccountId != backup.loginAccountId)
      tr('登录关联将更改', 'Linked login will change'),
    tr(
      '资产新增 $additions 项、移除 $removals 项',
      'Assets added $additions, removed $removals',
    ),
  ].join(tr('，', '. '));
}

Future<bool> restoreSelectedBackup(
  BuildContext context,
  VaultController vault, {
  required BackupLocation location,
  required bool Function() active,
  required ValueChanged<String> progress,
  Future<bool> Function({required bool onlyIfMissing})? qiniuConnection,
}) async {
  final backup = await chooseVaultBackup(
    context,
    vault,
    location: location,
    qiniuConnection: qiniuConnection,
    progress: progress,
    active: active,
  );
  if (backup == null || !context.mounted || !active()) return false;
  progress('正在读取并验证加密备份…');
  final snapshot = await vault.previewBackupContents(backup);
  final accounts = snapshot.accounts;
  final protectedFolders = {
    for (final folder in snapshot.noteFolders)
      if (folder.lockHash != null) folder.id,
  };
  bool protected(VaultNote note) =>
      note.lockHash != null ||
      note.folderLockHash != null ||
      protectedFolders.contains(note.folderId) ||
      vault.isNoteProtected(note);
  if (!context.mounted || !active()) return false;
  progress('');
  final existing = vault.accounts.map((a) => a.id).toSet();
  String title(VaultAccount a) =>
      [a.platform, a.label, a.username].where((s) => s.isNotEmpty).join(' · ');
  final choice =
      await showDialog<({String? accountId, String? assetId, String? noteId})>(
        context: context,
        useRootNavigator: false,
        builder: (ctx) => SimpleDialog(
          title: Text(
            '备份中的 ${snapshot.platforms.length} 个平台、${accounts.length} 个账户、${snapshot.notes.length} 篇备忘录',
          ),
          children: [
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, (
                accountId: null,
                assetId: null,
                noteId: null,
              )),
              child: const Text(
                '恢复整份备份',
                style: TextStyle(fontWeight: FontWeight.w700, color: leaf),
              ),
            ),
            const Divider(),
            for (final a in accounts)
              if (a.assets.isNotEmpty && existing.contains(a.id))
                SizedBox(
                  width: 420,
                  child: ExpansionTile(
                    tilePadding: const EdgeInsets.symmetric(horizontal: 24),
                    title: Text(title(a)),
                    subtitle: Text(
                      tr('恢复账户或单个资产', 'Restore account or individual asset'),
                    ),
                    children: [
                      ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 28,
                        ),
                        leading: const Icon(Icons.person_outline),
                        title: Text(tr('恢复整个账户', 'Restore entire account')),
                        onTap: () => Navigator.pop(ctx, (
                          accountId: a.id,
                          assetId: null,
                          noteId: null,
                        )),
                      ),
                      for (final asset in a.assets)
                        ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 28,
                          ),
                          leading: const Icon(Icons.inventory_2_outlined),
                          title: Text(asset.name),
                          subtitle: asset.expiresAt == null
                              ? null
                              : Text(shortDate(asset.expiresAt!)),
                          onTap: () => Navigator.pop(ctx, (
                            accountId: a.id,
                            assetId: asset.id,
                            noteId: null,
                          )),
                        ),
                    ],
                  ),
                )
              else
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, (
                    accountId: a.id,
                    assetId: null,
                    noteId: null,
                  )),
                  child: Text(title(a)),
                ),
            if (accounts.isNotEmpty && snapshot.notes.isNotEmpty)
              const Divider(),
            for (final note in snapshot.notes)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, (
                  accountId: null,
                  assetId: null,
                  noteId: note.id,
                )),
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.edit_note_outlined),
                  title: Text(
                    protected(note) ? '已锁定的备忘录' : note.displayTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(note.deletedAt == null ? '备忘录' : '最近删除'),
                ),
              ),
          ],
        ),
      );
  if (choice == null || !context.mounted || !active()) return false;
  final all = choice.accountId == null && choice.noteId == null;
  final asset = choice.assetId != null;
  final warning = all
      ? tr(
          '当前平台、账户、资产和备忘录将替换为备份内容。备份后新增的项目将移除。',
          'Platforms, accounts, assets and notes will revert to this backup. Items added since then will be removed.',
        )
      : choice.noteId != null
      ? tr(
          '将恢复这篇备忘录的内容、清单和文件夹。',
          'This will restore the note, checklist and folder.',
        )
      : asset
      ? tr(
          '仅恢复所选资产。当前密码、验证码和其他资产都将保留。',
          'Only the selected asset will be restored. Current passwords, verification codes and other assets will be kept.',
        )
      : tr(
          '此账户将使用备份中的登录信息、验证码、资产和有效期。',
          'This will restore the sign-in details, verification code, assets and expiration dates for this account.',
        );
  final detail = _backupDifference(
    vault,
    snapshot,
    choice.accountId,
    choice.assetId,
    choice.noteId,
  );
  final confirm = await showDialog<_RestoreMode>(
    context: context,
    useRootNavigator: false,
    builder: (ctx) => AlertDialog(
      title: Text(
        all
            ? tr('将保险箱恢复到这个时间点？', 'Restore the vault to this point in time?')
            : choice.noteId != null
            ? tr('恢复这篇备忘录？', 'Restore this note?')
            : asset
            ? tr('仅恢复这项资产？', 'Restore just this asset?')
            : tr('恢复此账户？', 'Restore this account?'),
      ),
      scrollable: true,
      content: Text(
        [
          detail,
          warning,
          if (location != BackupLocation.file)
            tr('开启同步的设备也会收到更改。', 'Changes will sync to your other devices.'),
          tr(
            '本机只保留最近一次恢复前的加密快照。',
            'This device keeps one encrypted snapshot from before the most recent restore.',
          ),
        ].join('\n\n'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
        if (!all)
          TextButton(
            onPressed: () => Navigator.pop(ctx, _RestoreMode.copy),
            child: Text(tr('恢复为副本', 'Restore as copy')),
          ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, _RestoreMode.replace),
          child: const Text('确认恢复'),
        ),
      ],
    ),
  );
  if (confirm == null || !context.mounted || !active()) return false;
  progress('正在恢复备份…');
  await vault.restoreBackup(
    backup,
    accountId: choice.accountId,
    assetId: choice.assetId,
    noteId: choice.noteId,
    asCopy: confirm == _RestoreMode.copy,
  );
  return true;
}
