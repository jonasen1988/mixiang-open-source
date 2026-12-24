import 'package:flutter/material.dart';

import '../accounts/account_details.dart';
import '../notes/notes_page.dart';
import '../ui/library.dart';
import '../ui/vault_resume_location.dart';
import '../vault/vault.dart';
import 'ai_tools.dart';

/// Resolves a chat result again locally, including after sync or a deletion.
class AiRecordPage extends StatefulWidget {
  const AiRecordPage({
    super.key,
    required this.vault,
    required this.target,
    required this.onChanged,
  });

  final VaultController vault;
  final AiRecordTarget target;
  final VoidCallback onChanged;

  @override
  State<AiRecordPage> createState() => _AiRecordPageState();
}

class _AiRecordPageState extends State<AiRecordPage> {
  late final noteLocation = VaultResumeLocation()..noteId = widget.target.id;

  void _openAccount(VaultAccount account) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => AiRecordPage(
          vault: widget.vault,
          target: AiRecordTarget('account', account.id, accountTitle(account)),
          onChanged: widget.onChanged,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.vault,
    builder: (context, _) {
      final vault = widget.vault;
      final target = widget.target;
      if (!vault.unlocked) return const SizedBox.shrink();
      if (target.kind == 'platform') {
        final platform = vault.platforms
            .where((p) => p.id == target.id)
            .firstOrNull;
        if (platform != null) {
          final accounts = vault.accounts.where(
            (a) => a.platformId == target.id,
          );
          return Scaffold(
            appBar: AppBar(title: Text(platform.name)),
            body: accounts.isEmpty
                ? const Center(child: Text('该平台还没有账户'))
                : ListView(
                    children: [
                      for (final account in accounts)
                        ListTile(
                          title: Text(accountTitle(account)),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => _openAccount(account),
                        ),
                    ],
                  ),
          );
        }
      } else if (target.kind == 'note') {
        if (vault.notes.any(
          (n) =>
              n.id == target.id &&
              n.deletedAt == null &&
              !vault.isNoteProtected(n),
        )) {
          return Scaffold(
            appBar: AppBar(title: const Text('备忘录')),
            body: SafeArea(
              child: VaultNotesPage(
                vault: vault,
                resumeLocation: noteLocation,
                onChanged: widget.onChanged,
              ),
            ),
          );
        }
      } else if (target.kind == 'account' || target.kind == 'asset') {
        final asset = target.kind == 'asset';
        final accountId = asset ? target.accountId : target.id;
        final account = vault.accounts
            .where((a) => a.id == accountId)
            .firstOrNull;
        final platform = vault.platforms
            .where((p) => p.id == account?.platformId)
            .firstOrNull;
        if (account != null && platform != null) {
          return AccountDetails(
            maskPasswords: vault.maskPasswords,
            account: account,
            accounts: vault.accounts,
            onOpenAccount: _openAccount,
            platform: platform,
            assetId: asset ? target.id : null,
          );
        }
      }
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: Text('这条记录已移除')),
      );
    },
  );
}
