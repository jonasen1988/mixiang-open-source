import 'package:flutter/material.dart';

import '../vault/vault.dart';
import 'asset_memo.dart';
import 'expiry_input.dart';
import '../ui/platform_support.dart';

/// Asset edits stay with the account draft until the user saves the account.
class AssetDraft {
  AssetDraft.fromAsset(VaultAsset asset)
    : _original = asset,
      id = asset.id,
      name = asset.name,
      notes = asset.notes,
      memoId = asset.memoId,
      expiresAt = asset.expiresAt,
      dateOnly = asset.expiryDateOnly,
      advanceReminder = asset.advanceReminder,
      expanded = false;

  AssetDraft.empty()
    : _original = null,
      id = VaultAsset.newId(),
      name = '',
      notes = '',
      dateOnly = true,
      advanceReminder = AssetAdvanceReminder.none,
      expanded = true;

  final VaultAsset? _original;
  final String id;
  String name, notes;
  String? memoId;
  DateTime? expiresAt;
  bool dateOnly;
  AssetAdvanceReminder advanceReminder;
  bool expanded;

  VaultAsset toAsset({bool trim = true}) => VaultAsset(
    id: id,
    name: trim ? name.trim() : name,
    type: _original?.type ?? '',
    identifier: _original?.identifier ?? '',
    notes: notes,
    memoId: memoId,
    expiresAt: expiresAt,
    expiryDateOnly: dateOnly,
    advanceReminder: advanceReminder,
  );
}

class AssetFields extends StatefulWidget {
  const AssetFields({
    super.key,
    required this.draft,
    required this.onRemove,
    this.vault,
  });
  final VaultController? vault;
  final AssetDraft draft;
  final VoidCallback onRemove;

  @override
  State<AssetFields> createState() => _AssetFieldsState();
}

class _AssetFieldsState extends State<AssetFields> {
  AssetDraft get asset => widget.draft;

  Widget _field(
    String id,
    String label,
    String value,
    ValueChanged<String> update, {
    int lines = 1,
  }) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: TextFormField(
      key: ValueKey('asset-$id-${asset.id}'),
      initialValue: value,
      onChanged: update,
      maxLines: lines,
      minLines: lines,
      textInputAction: lines == 1
          ? TextInputAction.next
          : TextInputAction.newline,
      autocorrect: false,
      enableSuggestions: false,
      validator: id == 'name'
          ? (v) => (v?.trim().isEmpty ?? true) ? '请输入资产名称' : null
          : null,
      decoration: InputDecoration(labelText: label),
    ),
  );

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 10),
    padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
    decoration: BoxDecoration(
      border: Border.all(color: const Color(0xffdbe3dc)),
      borderRadius: BorderRadius.circular(12),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: InkWell(
                onTap: () {
                  if (asset.expanded && asset.name.trim().isEmpty) {
                    Form.maybeOf(context)?.validate();
                    return;
                  }
                  setState(() => asset.expanded = !asset.expanded);
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Row(
                    children: [
                      const Icon(Icons.inventory_2_outlined, size: 18),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          asset.name.trim().isEmpty ? '新资产' : asset.name.trim(),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      Icon(
                        asset.expanded ? Icons.expand_less : Icons.expand_more,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: '移除资产',
              onPressed: widget.onRemove,
              icon: const Icon(Icons.delete_outline, size: 18),
            ),
          ],
        ),
        if (asset.expanded) ...[
          _field(
            'name',
            '资产名称',
            asset.name,
            (v) => setState(() => asset.name = v),
          ),
          _field(
            'notes',
            '资产备注',
            asset.notes,
            (v) => asset.notes = v,
            lines: 2,
          ),
          const SizedBox(height: 8),
          if (widget.vault case final vault?)
            AssetMemo(
              vault: vault,
              memoId: asset.memoId,
              onSelect: (id) => setState(() => asset.memoId = id),
            ),
          ExpiryInput(
            date: asset.expiresAt,
            dateOnly: asset.dateOnly,
            onChanged: (date, dateOnly) => setState(() {
              asset.expiresAt = date;
              asset.dateOnly = dateOnly;
              if (date == null) {
                asset.advanceReminder = AssetAdvanceReminder.none;
              }
            }),
          ),
          if (!isWindowsDesktop && asset.expiresAt != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: DropdownButtonFormField<AssetAdvanceReminder>(
                initialValue: asset.advanceReminder,
                decoration: InputDecoration(
                  labelText: '到期前提醒',
                  helperText: asset.advanceReminder == AssetAdvanceReminder.none
                      ? null
                      : asset.dateOnly
                      ? '提醒当天上午 9 点通知'
                      : '提醒当天按到期时分通知',
                ),
                items: [
                  for (final value in AssetAdvanceReminder.values)
                    DropdownMenuItem(value: value, child: Text(value.label)),
                ],
                onChanged: (value) {
                  if (value != null) {
                    setState(() => asset.advanceReminder = value);
                  }
                },
              ),
            ),
        ],
      ],
    ),
  );
}
