part of 'vault.dart';

extension AssetBatch on VaultController {
  /// Validate the entire preview against the live vault inside its write queue.
  /// Only dates and reminders are copied. Other fields always come from disk.
  Future<void> applyAssetSchedule(
    Map<VaultAccount, Map<String, VaultAsset>> preview, {
    required bool Function() active,
  }) => _run((generation) async {
    final key = _unlockedKey;
    final disk = _disk.copy();
    final live = {for (final a in accounts) a.id: a};
    for (final entry in preview.entries) {
      final current = live.remove(entry.key.id);
      if (current == null ||
          !entry.key._sameContent(current) ||
          entry.value.keys.any(
            (id) => !current.assets.any((a) => a.id == id),
          )) {
        throw VaultException(
          tr('资产已变动，请重新确认。', 'The assets have changed. Review again.'),
        );
      }
      final next = current.withAssets([
        for (final a in current.assets)
          if (entry.value[a.id] case final updated?)
            VaultAsset._fromMap({
              ...a._toMap(),
              'expiresAt': updated._toMap()['expiresAt'],
              'expiryDateOnly': updated.expiryDateOnly,
              'advanceReminderDays': updated.advanceReminder.days,
            })
          else
            a,
      ]);
      disk.records[current.id] = await _encryptItem(
        disk,
        key,
        current.id,
        next,
      );
    }
    _checkGeneration(generation);
    if (!active()) throw VaultException(tr('操作已取消。', 'Operation cancelled.'));
    if (preview.isNotEmpty) {
      await _publish(disk, key, generation, localEdit: true);
    }
  });
}
