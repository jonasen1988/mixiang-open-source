import 'package:flutter/material.dart';

import '../vault/vault.dart';
import 'l10n.dart';
import 'style.dart';
import 'verify_master_password.dart';

class VaultHealthPage extends StatelessWidget {
  const VaultHealthPage({
    super.key,
    required this.vault,
    this.onChanged,
    this.onOpenAccount,
    this.initialTab = 0,
    this.onTab,
    this.onClose,
  });
  final VaultController vault;
  final VoidCallback? onChanged, onClose;
  final int initialTab;
  final ValueChanged<int>? onTab;
  final ValueChanged<VaultAccount>? onOpenAccount;

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 3,
    initialIndex: initialTab,
    child: Scaffold(
      appBar: AppBar(
        leading: onClose == null ? null : BackButton(onPressed: onClose),
        title: Text(tr('安全与恢复', 'Security & recovery')),
        bottom: TabBar(
          onTap: onTab,
          dividerColor: line,
          labelPadding: const EdgeInsets.symmetric(horizontal: 4),
          tabs: [
            Tab(text: tr('安全体检', 'Checkup')),
            Tab(text: tr('回收站', 'Trash')),
            Tab(text: tr('密码历史', 'Passwords')),
          ],
        ),
      ),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: vault,
          builder: (context, _) => vault.unlocked
              ? NotificationListener<ScrollEndNotification>(
                  onNotification: (event) {
                    if (event.depth == 0 &&
                        event.metrics.axis == Axis.horizontal) {
                      onTab?.call(DefaultTabController.of(context).index);
                    }
                    return false;
                  },
                  child: TabBarView(
                    children: [
                      _checkup(),
                      _history(context, passwords: false),
                      _history(context, passwords: true),
                    ],
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ),
    ),
  );

  Widget _list(String key, List<Widget> rows) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 760),
      child: ListView.separated(
        key: PageStorageKey(key),
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 32),
        itemCount: rows.length,
        separatorBuilder: (_, _) => const SizedBox(height: 10),
        itemBuilder: (_, i) => rows[i],
      ),
    ),
  );

  Widget _card(Widget child) => Material(
    color: Colors.white,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(14),
      side: const BorderSide(color: line),
    ),
    clipBehavior: Clip.antiAlias,
    child: child,
  );

  Widget _checkup() {
    final accounts = {for (final a in vault.accounts) a.id: a};
    final checks = checkVaultAccounts(vault.accounts);
    final count = checks.values.expand((ids) => ids).toSet().length;
    return _list('vault-checkup', [
      _card(
        ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 8,
          ),
          leading: Icon(
            count == 0 ? Icons.verified_user_outlined : Icons.shield_outlined,
            color: leaf,
          ),
          title: Text(
            count == 0
                ? tr('本次检查未发现问题', 'No issues found in these checks')
                : tr(
                    '$count 个账户建议检查',
                    '${englishCount(count, 'account')} to review',
                  ),
          ),
          subtitle: Text(
            tr(
              '仅在本机检查，不会上传密码。',
              'Runs on this device. No passwords are uploaded.',
            ),
          ),
        ),
      ),
      for (final check in VaultCheck.values)
        _card(_checkRow(check, checks[check]!, accounts)),
    ]);
  }

  Widget _checkRow(
    VaultCheck check,
    List<String> ids,
    Map<String, VaultAccount> accounts,
  ) {
    final (icon, title) = switch (check) {
      VaultCheck.reused => (
        Icons.copy_outlined,
        tr('重复使用密码', 'Reused passwords'),
      ),
      VaultCheck.short => (
        Icons.password,
        tr('密码少于 8 位', 'Passwords shorter than 8 characters'),
      ),
      VaultCheck.noTwoFactor => (
        Icons.phonelink_lock,
        tr('未记录 2FA', 'No 2FA saved'),
      ),
      VaultCheck.invalidLink => (
        Icons.link_off,
        tr('登录关联失效', 'Broken sign-in links'),
      ),
      VaultCheck.conflictCopy => (
        Icons.difference_outlined,
        tr('待核对的冲突副本', 'Conflict copies to review'),
      ),
    };
    final header = Text('$title · ${ids.length}');
    if (ids.isEmpty) {
      return ListTile(
        leading: Icon(icon, color: slate),
        title: header,
        trailing: const Icon(Icons.check, color: leaf),
      );
    }
    return ExpansionTile(
      key: PageStorageKey(check),
      leading: Icon(icon, color: leaf),
      title: header,
      shape: const Border(),
      children: [
        if (check == VaultCheck.conflictCopy)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Text(
              tr(
                '请与原账户核对。确认保留后，移除别名末尾的「（冲突副本）」即可取消提醒。',
                'Compare this copy with the original. To keep it and dismiss the reminder, remove the conflict suffix from its alias.',
              ),
            ),
          ),
        if (check == VaultCheck.noTwoFactor)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Text(
              tr(
                '仅表示秘箱里没有保存验证码，请到对应平台确认是否开启。',
                'Check each service separately. A missing code here does not indicate its 2FA status.',
              ),
            ),
          ),
        for (final id in ids)
          ListTile(
            title: Text(accounts[id]!.platform),
            subtitle: Text(
              [
                accounts[id]!.label,
                accounts[id]!.username,
              ].where((s) => s.isNotEmpty).join(' · '),
            ),
            trailing: onOpenAccount == null
                ? null
                : const Icon(Icons.chevron_right),
            onTap: onOpenAccount == null
                ? null
                : () => onOpenAccount!(accounts[id]!),
          ),
      ],
    );
  }

  Widget _history(BuildContext context, {required bool passwords}) {
    if (vault.historyUnavailable) {
      return _list('history-repair', [
        Text(
          tr(
            '无法验证本机历史记录，已暂停记录。当前保险箱数据仍可使用。',
            'Local history could not be verified. Collection is paused. Your current vault is available.',
          ),
        ),
        OutlinedButton(
          onPressed: () => _verify(
            context,
            title: tr('重置历史记录？', 'Reset history?'),
            description: tr(
              '清空损坏的本机回收站和密码历史，保留当前账户和资产。',
              'Clear damaged local trash and password history. Keep current accounts and assets.',
            ),
            label: tr('重置', 'Reset'),
            destructive: true,
            verify: vault.resetDamagedHistory,
          ),
          child: Text(tr('重置历史记录', 'Reset history')),
        ),
      ]);
    }
    final entries = vault.recoveryEntries.where(
      (i) => i.isPassword == passwords,
    );
    return _list(passwords ? 'vault-passwords' : 'vault-trash', [
      if (passwords)
        _card(
          SwitchListTile(
            title: Text(tr('保留历史密码', 'Keep password history')),
            subtitle: Text(
              tr(
                '每个账户保留最近 5 次旧密码，仅在本机加密保存。删除账户会清除其密码历史。',
                'Keep up to 5 previous passwords per account, encrypted on this device only. Deleting an account clears its password history.',
              ),
            ),
            value: vault.passwordHistoryEnabled,
            onChanged: (value) => _verify(
              context,
              title: value
                  ? tr('保留历史密码？', 'Keep password history?')
                  : tr('关闭并清除密码历史？', 'Turn off and clear password history?'),
              description: value
                  ? tr(
                      '从下次更改密码开始记录。',
                      'Start recording with the next password change.',
                    )
                  : tr(
                      '本机所有旧密码将被删除。当前密码和回收站中的内容会保留。',
                      'Delete all local password history. Current passwords and trash are unchanged.',
                    ),
              label: value
                  ? tr('开启', 'Enable')
                  : tr('关闭并清除', 'Turn off and clear'),
              destructive: !value,
              verify: (p) => vault.setPasswordHistory(value, p),
            ),
          ),
        )
      else
        Text(
          tr(
            '删除的平台、账户和资产在本机加密保留 30 天。请先恢复所属平台和账户，再恢复资产。',
            'Deleted platforms, accounts and assets are encrypted on this device for 30 days. Restore platforms and accounts before their assets.',
          ),
        ),
      if (entries.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 56),
          child: Center(
            child: Text(
              passwords
                  ? tr('暂无密码历史', 'No password history')
                  : tr('回收站为空', 'Trash is empty'),
              style: const TextStyle(color: slate),
            ),
          ),
        ),
      for (final entry in entries) _historyRow(context, entry),
    ]);
  }

  Widget _historyRow(BuildContext context, VaultHistoryItem entry) {
    final (icon, type) = switch (entry.kind) {
      VaultHistoryKind.account => (Icons.person_outline, tr('账户', 'Account')),
      VaultHistoryKind.platform => (
        Icons.folder_outlined,
        tr('平台', 'Platform'),
      ),
      VaultHistoryKind.asset => (Icons.inventory_2_outlined, tr('资产', 'Asset')),
      VaultHistoryKind.password => (
        Icons.key_outlined,
        tr('旧密码', 'Previous password'),
      ),
    };
    final source = entry.localEdit
        ? tr('本机', 'This device')
        : tr('同步或备份恢复', 'Sync or backup restore');
    return _card(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            leading: Icon(icon, color: leaf),
            title: Text(entry.label),
            subtitle: Text(
              '$type · $source\n${shortDate(entry.createdAt, includeTime: true)}',
            ),
            isThreeLine: true,
          ),
          Wrap(
            alignment: WrapAlignment.end,
            children: [
              TextButton(
                onPressed: () => _verify(
                  context,
                  title: tr('永久删除？', 'Delete permanently?'),
                  description: tr(
                    '仅移除此条本机记录，无法撤销。',
                    'Remove just this local entry. This cannot be undone.',
                  ),
                  label: tr('永久删除', 'Delete permanently'),
                  destructive: true,
                  verify: (p) => vault.purgeHistoryEntry(entry, p),
                ),
                child: Text(
                  tr('永久删除', 'Delete permanently'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
              TextButton.icon(
                onPressed: () {
                  final baseline = vault.accounts
                      .where((a) => a.id == entry.ownerId)
                      .firstOrNull;
                  _verify(
                    context,
                    title: entry.isPassword
                        ? tr('恢复旧密码？', 'Restore previous password?')
                        : tr('恢复记录？', 'Restore item?'),
                    description: entry.isPassword
                        ? tr(
                            '只替换该账户的密码。当前密码会移入密码历史，2FA 和资产保持不变。',
                            'Replace only this password. The current one moves to history. 2FA and assets are unchanged.',
                          )
                        : tr(
                            '恢复后会参与正常同步，不会覆盖已有记录。',
                            'The restored item will sync normally. Existing records are preserved.',
                          ),
                    label: tr('恢复', 'Restore'),
                    verify: (p) =>
                        vault.restoreHistoryEntry(entry, p, baseline: baseline),
                    restored: true,
                  );
                },
                icon: const Icon(Icons.restore_outlined),
                label: Text(tr('恢复', 'Restore')),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _verify(
    BuildContext context, {
    required String title,
    required String description,
    required String label,
    required Future<void> Function(String) verify,
    bool destructive = false,
    bool restored = false,
  }) async {
    final session = vault.sessionGeneration;
    final success = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => VerifyMasterPassword(
        vault: vault,
        session: session,
        inputKey: const ValueKey('history-master'),
        confirmKey: const ValueKey('history-confirm'),
        title: title,
        description: description,
        confirmLabel: label,
        destructive: destructive,
        verify: verify,
      ),
    );
    if (success != true ||
        !context.mounted ||
        session != vault.sessionGeneration ||
        !vault.unlocked) {
      return;
    }
    if (restored) onChanged?.call();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          restored
              ? tr('已恢复', 'Restored')
              : tr('本机记录已更新', 'Local history updated'),
        ),
      ),
    );
  }
}
