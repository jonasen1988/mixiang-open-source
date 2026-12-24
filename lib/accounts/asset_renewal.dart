import 'package:flutter/material.dart';

import '../ui/l10n.dart';
import '../ui/style.dart';
import '../vault/vault.dart';
import 'reminders.dart';

/// Add calendar months to a valid expiry, or to today for expired assets.
/// Keep wall-clock time and clamp the day to the destination month's length.
DateTime renewalDate(VaultAsset asset, int months, DateTime now) {
  final previous = asset.expiresAt!;
  final base =
      now.isBefore(expiryBoundary(previous, dateOnly: asset.expiryDateOnly))
      ? previous
      : now;
  final month = base.month + months;
  final last = DateTime(base.year, month + 1, 0).day;
  return DateTime(
    base.year,
    month,
    base.day.clamp(1, last),
    previous.hour,
    previous.minute,
    previous.second,
    previous.millisecond,
    previous.microsecond,
  );
}

class AssetRenewal extends StatefulWidget {
  const AssetRenewal({
    super.key,
    required this.vault,
    required this.accountId,
    required this.asset,
    this.onChanged,
  });
  final VaultController vault;
  final String accountId;
  final VaultAsset asset;
  final VoidCallback? onChanged;

  @override
  State<AssetRenewal> createState() => _AssetRenewalState();
}

class _AssetRenewalState extends State<AssetRenewal> {
  bool _busy = false;

  Future<void> _renew() async {
    if (_busy) return;
    final vault = widget.vault;
    final session = vault.sessionGeneration;
    final original = widget.asset;
    final accountId = widget.accountId;
    bool current() =>
        mounted &&
        vault.unlocked &&
        vault.sessionGeneration == session &&
        widget.accountId == accountId &&
        widget.asset.id == original.id;
    void report(String text) {
      if (!current()) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(text)));
    }

    setState(() => _busy = true);
    try {
      final date = await showDialog<DateTime>(
        context: context,
        useRootNavigator: false,
        builder: (_) => _RenewalDialog(asset: original),
      );
      if (date == null || !current()) return;
      // A sync may have edited a different field while the sheet was open.
      final account = vault.accounts
          .where((a) => a.id == accountId)
          .firstOrNull;
      final latest = account?.assets
          .where((a) => a.id == original.id)
          .firstOrNull;
      if (account == null ||
          latest == null ||
          latest.expiresAt != original.expiresAt ||
          latest.expiryDateOnly != original.expiryDateOnly ||
          latest.name != original.name) {
        report(tr('资产已更新，请重新确认日期', 'Asset changed. Check the date again.'));
        return;
      }
      final updated = account.withAssets([
        for (final asset in account.assets)
          asset.id == latest.id ? asset.withExpiry(date) : asset,
      ]);
      bool conflict = false;
      await vault.saveAccount(
        updated,
        baseline: account,
        onConflictCopy: (_) => conflict = true,
      );
      if (!current()) return;
      widget.onChanged?.call();
      report(
        conflict
            ? tr(
                '账户已更新，续费记录已存入冲突副本',
                'Account changed. Renewal saved to a conflict copy.',
              )
            : tr('已更新到期时间', 'Expiry updated'),
      );
    } catch (e) {
      report(displayError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: _busy ? null : _renew,
    icon: const Icon(Icons.update_rounded, size: 18),
    label: Text(tr('续费', 'Renew')),
  );
}

class _RenewalDialog extends StatefulWidget {
  const _RenewalDialog({required this.asset});
  final VaultAsset asset;

  @override
  State<_RenewalDialog> createState() => _RenewalDialogState();
}

class _RenewalDialogState extends State<_RenewalDialog> {
  final now = DateTime.now();
  int? months = 1;
  late DateTime selected = renewalDate(widget.asset, 1, now);

  Future<void> _choose() async {
    final current = widget.asset.expiresAt!;
    final base = current.isAfter(now) ? current : now;
    final first = DateTime(base.year, base.month, base.day + 1);
    final date = await showDatePicker(
      context: context,
      useRootNavigator: false,
      initialDate: selected,
      firstDate: first,
      lastDate: DateTime(first.year + 100, 12, 31),
    );
    if (!mounted || date == null) return;
    setState(() {
      months = null;
      selected = DateTime(
        date.year,
        date.month,
        date.day,
        current.hour,
        current.minute,
        current.second,
        current.millisecond,
        current.microsecond,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final asset = widget.asset;
    final old = asset.expiresAt!;
    final expired = !now.isBefore(
      expiryBoundary(old, dateOnly: asset.expiryDateOnly),
    );
    return AlertDialog(
      scrollable: true,
      title: Text(tr('记录续费', 'Record renewal')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(asset.name, style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text(tr('原到期时间', 'Previous expiry')),
          Text(displayExpiry(old, dateOnly: asset.expiryDateOnly)),
          if (expired)
            Text(
              tr('已过期，从今天起算', 'Expired. Starts today.'),
              style: const TextStyle(color: slate),
            ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final m in [1, 3, 6, 12])
                ChoiceChip(
                  label: Text(
                    m == 12
                        ? tr('1 年', '1 year')
                        : tr('$m 个月', englishCount(m, 'month')),
                  ),
                  selected: months == m,
                  onSelected: (_) => setState(() {
                    months = m;
                    selected = renewalDate(asset, m, now);
                  }),
                ),
              ActionChip(
                label: Text(tr('自选日期', 'Custom date')),
                onPressed: _choose,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(tr('新到期时间', 'New expiry')),
          Text(
            displayExpiry(selected, dateOnly: asset.expiryDateOnly),
            style: const TextStyle(color: leaf, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Text(
            tr(
              '仅更新秘箱中的日期，不会扣款。',
              'Changes the date in your vault only. No payment is made.',
            ),
            style: const TextStyle(fontSize: 12, color: slate),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(tr('取消', 'Cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(selected),
          child: Text(tr('确认更新', 'Update')),
        ),
      ],
    );
  }
}
