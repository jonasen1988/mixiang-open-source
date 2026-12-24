import 'package:flutter/material.dart';

import '../notes/notes_page.dart';
import '../ui/l10n.dart';
import '../ui/style.dart';
import '../vault/vault.dart';

/// Only the ID belongs to the asset. Every presentation resolves the latest
/// note and protection flags, including inherited folder protection.
class AssetMemo extends StatelessWidget {
  const AssetMemo({
    super.key,
    required this.vault,
    required this.memoId,
    this.onSelect,
    this.onChanged,
  });
  final VaultController vault;
  final String? memoId;
  final ValueChanged<String?>? onSelect;
  final VoidCallback? onChanged;

  Future<void> _choose(BuildContext context) async {
    final session = vault.sessionGeneration;
    final id = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => VaultNotesPage(vault: vault, pickForAsset: true),
      ),
    );
    if (!context.mounted ||
        !vault.unlocked ||
        vault.sessionGeneration != session ||
        id == null) {
      return;
    }
    if (vault.notes.any((n) => n.id == id && n.deletedAt == null)) {
      onSelect?.call(id);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: vault,
    builder: (context, _) {
      if (!vault.unlocked) return const SizedBox.shrink();
      if (memoId == null) {
        return Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => _choose(context),
            icon: const Icon(Icons.link_rounded),
            label: Text(tr('关联备忘录', 'Link note')),
          ),
        );
      }
      final memo = vault.notes
          .where((n) => n.id == memoId && n.deletedAt == null)
          .firstOrNull;
      final locked = memo != null && vault.isNoteProtected(memo);
      return ListTile(
        leading: Icon(
          locked ? Icons.lock_outline : Icons.sticky_note_2_outlined,
          color: leaf,
        ),
        title: Text(tr('关联备忘录', 'Linked note')),
        subtitle: Text(
          memo == null
              ? tr('备忘录不可用', 'Note unavailable')
              : locked
              ? tr('已锁定的备忘录', 'Locked note')
              : memo.displayTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: onSelect != null
            ? IconButton(
                icon: const Icon(Icons.link_off),
                tooltip: tr('解除关联', 'Unlink'),
                onPressed: () => onSelect!(null),
              )
            : memo == null
            ? null
            : const Icon(Icons.chevron_right),
        onTap: onSelect != null
            ? () => _choose(context)
            : memo == null
            ? null
            : () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => VaultNotesPage(
                    vault: vault,
                    linkedNoteId: memo.id,
                    onChanged: onChanged,
                  ),
                ),
              ),
      );
    },
  );
}
