import 'package:flutter/material.dart';

import '../vault/vault.dart';
import 'l10n.dart';
import 'verify_master_password.dart';

class NoteSecuritySettings extends StatelessWidget {
  const NoteSecuritySettings({super.key, required this.vault, this.onChanged});
  final VaultController vault;
  final VoidCallback? onChanged;

  Future<void> _authorize(BuildContext context, {bool? include}) async {
    final session = vault.sessionGeneration;
    final changed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => VerifyMasterPassword(
        vault: vault,
        session: session,
        inputKey: const ValueKey('note-security-master'),
        confirmKey: const ValueKey('confirm-note-security'),
        title: include == null
            ? tr('移除全部独立密码？', 'Remove all separate passwords?')
            : include
            ? tr('允许搜索加锁的备忘录？', 'Include locked notes in search?')
            : tr('从搜索中排除加锁的备忘录？', 'Exclude locked notes from search?'),
        description: include == null
            ? tr(
                '所有备忘录和文件夹（含最近删除）都将解除密码保护。内容和录音会保留。此操作不会修改主密码。',
                'All notes and folders, including Recently Deleted, will lose their separate locks. Your content, recordings and master password stay unchanged.',
              )
            : tr(
                '修改搜索范围需要验证当前保险箱主密码。',
                'Verify your current master password to change the search scope.',
              ),
        destructive: include == null,
        confirmLabel: include == null
            ? tr('全部移除', 'Remove all')
            : tr('确认修改', 'Confirm'),
        verify: (password) => include == null
            ? vault.clearNotePasswords(password)
            : vault.setIncludeLockedNotesInSearch(include, password),
      ),
    );
    if (changed != true ||
        !context.mounted ||
        !vault.unlocked ||
        session != vault.sessionGeneration) {
      return;
    }
    onChanged?.call();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          include == null
              ? tr('已移除全部备忘录和文件夹密码。', 'All note and folder passwords removed.')
              : tr('已更新备忘录搜索设置。', 'Note search settings updated.'),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: vault,
    builder: (context, _) => !vault.unlocked
        ? const SizedBox.shrink()
        : Column(
            children: [
              SwitchListTile(
                key: const ValueKey('search-locked-notes'),
                secondary: const Icon(Icons.manage_search_outlined),
                title: Text(tr('搜索加锁的备忘录', 'Search locked notes')),
                subtitle: Text(
                  tr(
                    '含加锁文件夹中的备忘录。匹配后仍需输入独立密码才能查看。',
                    'Includes notes in locked folders. Opening a match still requires its password.',
                  ),
                ),
                value: vault.includeLockedNotesInSearch,
                onChanged: (enabled) => _authorize(context, include: enabled),
              ),
              const Divider(height: 1),
              ListTile(
                key: const ValueKey('remove-note-passwords'),
                leading: const Icon(Icons.lock_reset_outlined),
                title: Text(
                  tr('移除所有备忘录和文件夹密码', 'Remove all note and folder passwords'),
                ),
                subtitle: Text(
                  tr(
                    '忘记独立密码时，用当前主密码验证后移除。',
                    'Use your current master password if you forget a separate password.',
                  ),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _authorize(context),
              ),
            ],
          ),
  );
}
