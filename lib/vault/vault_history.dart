part of 'vault.dart';

enum VaultHistoryKind { platform, account, asset, password }

/// Browsing exposes labels and timestamps only. The private body stays sealed
/// until the owner re-enters the current master password.
class VaultHistoryItem {
  const VaultHistoryItem._(
    this.id,
    this.kind,
    this.ownerId,
    this.label,
    this.createdAt,
    this.localEdit,
    this._body,
  );
  final String id, ownerId, label, _body;
  final VaultHistoryKind kind;
  final DateTime createdAt;
  final bool localEdit;
  bool get isPassword => kind == VaultHistoryKind.password;
  bool expiredAt(DateTime now) =>
      !isPassword && now.difference(createdAt) >= const Duration(days: 30);

  Map<String, dynamic> _toMap() => {
    'id': id,
    'owner': ownerId,
    'kind': kind.name,
    'label': label,
    'time': createdAt.toUtc().toIso8601String(),
    'local': localEdit,
    'body': _body,
  };

  factory VaultHistoryItem._read(Map row) => VaultHistoryItem._(
    row['id'] as String,
    VaultHistoryKind.values.byName(row['kind'] as String),
    row['owner'] as String,
    row['label'] as String,
    DateTime.parse(row['time'] as String),
    row['local'] as bool,
    row['body'] as String,
  );
}

// Separate from synced records. Older peers still process normal tombstones
// and snapshots, and neither sync nor backup exports local history.
class _History {
  const _History({
    this.items = const [],
    this.enabled = true,
    this.damaged = false,
  });
  final List<VaultHistoryItem> items;
  final bool enabled, damaged;

  static Future<_History> load(_Disk disk, SecretKey key) async {
    final sealed = disk.recoveryArchive;
    if (sealed == null) return const _History();
    const invalid = _History(enabled: false, damaged: true);
    try {
      final bytes = await _open(key, sealed, '${disk.id}/history/v1');
      final data = jsonDecode(utf8.decode(bytes)) as Map;
      final rows = data['items'] as List;
      final now = DateTime.now();
      final result = _History(
        enabled: data['enabled'] == true,
        items: rows
            .cast<Map>()
            .map(VaultHistoryItem._read)
            .where((e) => !e.expiredAt(now))
            .toList(),
      );
      if (rows.length != result.items.length) await result.save(disk, key);
      return result;
    } on SecretBoxAuthenticationError {
      // A damaged auxiliary archive cannot block access to the live vault.
      return invalid;
    } on FormatException {
      return invalid;
    }
  }

  Future<void> save(_Disk disk, SecretKey key) async {
    disk.recoveryArchive = enabled && items.isEmpty
        ? null
        : await _seal(
            key,
            utf8.encode(
              jsonEncode({
                'enabled': enabled,
                'items': items.map((e) => e._toMap()).toList(),
              }),
            ),
            '${disk.id}/history/v1',
          );
  }
}

String _historyAccountLabel(VaultAccount a) =>
    [a.platform, a.label, a.username].where((s) => s.isNotEmpty).join(' · ');

extension VaultHistory on VaultController {
  bool get passwordHistoryEnabled => unlocked && _history.enabled;
  bool get historyUnavailable => unlocked && _history.damaged;
  List<VaultHistoryItem> get recoveryEntries {
    final now = DateTime.now();
    return List.unmodifiable(
      _history.items.where((item) => !item.expiredAt(now)),
    );
  }

  // Compare the live library with its fully merged successor before _store.
  // Local edits, a remote delete, and a backup restore all pass through here.
  Future<_History> _captureChanges(
    _Disk disk,
    SecretKey key,
    _Library after,
    bool localEdit,
    VaultHistoryItem? restored,
  ) async {
    final before = _history;
    if (before.damaged) return before;
    final now = DateTime.now().toUtc();
    final added = <VaultHistoryItem>[];
    Future<void> keep(
      VaultHistoryKind kind,
      String owner,
      String label,
      Map data,
    ) async {
      final id = _newUuid();
      final bytes = utf8.encode(jsonEncode(data));
      try {
        final body = await _seal(key, bytes, '${disk.id}/history/v1/$id');
        added.add(
          VaultHistoryItem._(id, kind, owner, label, now, localEdit, body),
        );
      } finally {
        bytes.fillRange(0, bytes.length, 0);
      }
    }

    for (final platform in _platforms) {
      if (!after.platforms.containsKey(platform.id)) {
        await keep(
          VaultHistoryKind.platform,
          platform.id,
          platform.name,
          platform._toMap(),
        );
      }
    }
    for (final old in _accounts) {
      if (disk.records[old.id]?.payload == _disk.records[old.id]?.payload) {
        continue;
      }
      final next = after.items[old.id];
      final label = _historyAccountLabel(old);
      if (next is! VaultAccount) {
        await keep(VaultHistoryKind.account, old.id, label, old._toMap());
        continue;
      }
      if (before.enabled &&
          old.password.isNotEmpty &&
          old.password != next.password) {
        await keep(VaultHistoryKind.password, old.id, label, {
          'password': old.password,
        });
      }
      final retained = next.assets.map((a) => a.id).toSet();
      for (final asset in old.assets.where((a) => !retained.contains(a.id))) {
        await keep(
          VaultHistoryKind.asset,
          old.id,
          '${asset.name} · $label',
          asset._toMap(),
        );
      }
    }
    final counts = <String, int>{};
    final kept = <VaultHistoryItem>[];
    for (final item in added.followedBy(before.items)) {
      if (item == restored || item.expiredAt(now)) continue;
      if (item.isPassword) {
        if (after.items[item.ownerId] is! VaultAccount) continue;
        final count = counts.update(
          item.ownerId,
          (v) => v + 1,
          ifAbsent: () => 1,
        );
        if (count > 5) continue;
      }
      kept.add(item);
    }
    if (added.isEmpty && kept.length == before.items.length) return before;
    final result = _History(items: kept, enabled: before.enabled);
    await result.save(disk, key);
    return result;
  }

  Future<void> _editHistory(
    String password,
    _History Function(_History) edit,
  ) => _run((generation) async {
    final key = await _verifiedMasterKey(password, generation);
    try {
      final next = edit(_history);
      final disk = _disk.copy();
      await next.save(disk, key);
      await _saveDevicePreferences(disk, generation, history: next);
    } finally {
      key.destroy();
    }
  });

  Future<void> setPasswordHistory(bool value, String password) =>
      _editHistory(password, (old) {
        if (old.damaged) throw _historyChanged();
        return _History(
          enabled: value,
          items: old.items.where((item) => value || !item.isPassword).toList(),
        );
      });

  Future<void> purgeHistoryEntry(VaultHistoryItem item, String password) =>
      _editHistory(password, (old) {
        if (!old.items.contains(item)) throw _historyChanged();
        return _History(
          enabled: old.enabled,
          items: old.items.where((e) => e != item).toList(),
        );
      });

  Future<void> resetDamagedHistory(String password) =>
      _editHistory(password, (old) {
        if (!old.damaged) throw _historyChanged();
        return const _History(enabled: false);
      });

  VaultException _historyChanged() => VaultException(
    tr(
      '记录已变动或过期，请重新选择。',
      'The record has changed or expired. Select it again.',
    ),
    code: 'history_changed',
  );

  Future<void> restoreHistoryEntry(
    VaultHistoryItem item,
    String password, {
    VaultAccount? baseline,
  }) => _run((generation) async {
    final key = await _verifiedMasterKey(password, generation);
    try {
      if (!_history.items.contains(item) || item.expiredAt(DateTime.now())) {
        throw _historyChanged();
      }
      final disk = _disk.copy();
      final bytes = await _open(
        key,
        item._body,
        '${disk.id}/history/v1/${item.id}',
      );
      final data = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final id = item.ownerId;
      final current = _items[id];
      final duplicate = VaultException(
        tr(
          '已有同名平台或相同标识的记录，未覆盖现有数据。',
          'A matching platform name or record ID exists. Nothing was overwritten.',
        ),
        code: 'history_duplicate',
      );
      final _VaultItem result;
      switch (item.kind) {
        case VaultHistoryKind.platform:
          if (current != null ||
              _platforms.any(
                (p) =>
                    p.name.toLowerCase() ==
                    (data['name'] as String).toLowerCase(),
              )) {
            throw duplicate;
          }
          result = VaultPlatform(id: id, name: data['name'] as String);
        case VaultHistoryKind.account:
          if (current != null) throw duplicate;
          final account = VaultAccount._fromMap(data);
          final parent = _items[account.platformId];
          if (parent is! VaultPlatform) {
            throw VaultException(
              tr('请先恢复所属平台。', 'Restore the parent platform first.'),
            );
          }
          _checkLoginAccount(account, null);
          result = account._withPlatform(parent);
        case VaultHistoryKind.asset:
          if (current is! VaultAccount) {
            throw VaultException(
              tr('请先恢复所属账户。', 'Restore the parent account first.'),
            );
          }
          final asset = VaultAsset._fromMap(data);
          if (current.assets.any((a) => a.id == asset.id)) throw duplicate;
          result = current.withAssets([...current.assets, asset]);
        case VaultHistoryKind.password:
          if (current is! VaultAccount ||
              baseline?.id != id ||
              !current._sameContent(baseline) ||
              !passwordHistoryEnabled) {
            throw _historyChanged();
          }
          if (current.password == data['password']) {
            throw VaultException(
              tr('该密码与当前密码相同。', 'This password is already in use.'),
            );
          }
          result = VaultAccount._fromMap({
            ...current._toMap(),
            'password': data['password'],
          });
      }
      if (result.id != id) throw _historyChanged();
      disk.records[id] = await _encryptItem(disk, key, id, result);
      await _publish(disk, key, generation, localEdit: true, restored: item);
    } finally {
      key.destroy();
    }
  });
}

enum VaultCheck { reused, short, noTwoFactor, invalidLink, conflictCopy }

/// Returns only the affected account IDs. No password, 2FA key, or password
/// digest is returned to the view or written to a report.
Map<VaultCheck, List<String>> checkVaultAccounts(List<VaultAccount> accounts) {
  final checks = {for (final check in VaultCheck.values) check: <String>[]};
  final byId = {for (final a in accounts) a.id: a};
  final used = <String>{}, reused = <String>{};
  for (final account in accounts) {
    final password = account.password;
    if (password.isNotEmpty && !used.add(password)) reused.add(password);
  }
  final valid = <String, bool>{};
  bool validLogin(VaultAccount current) {
    final path = <String>[];
    while (!valid.containsKey(current.id)) {
      valid[current.id] = false;
      path.add(current.id);
      final target = current.loginAccountId;
      if (target == null) {
        valid[current.id] = true;
        break;
      }
      final next = byId[target];
      if (next == null || next.platformId == current.platformId) break;
      current = next;
    }
    final result = valid[current.id]!;
    for (final id in path) {
      valid[id] = result;
    }
    return result;
  }

  for (final a in accounts) {
    if (reused.contains(a.password)) checks[VaultCheck.reused]!.add(a.id);
    if (a.password.isNotEmpty) {
      if (a.password.runes.length < 8) checks[VaultCheck.short]!.add(a.id);
      if (a.otpauthUri?.trim().isNotEmpty != true) {
        checks[VaultCheck.noTwoFactor]!.add(a.id);
      }
    }
    if (!validLogin(a)) checks[VaultCheck.invalidLink]!.add(a.id);
    if (a.label.endsWith('（冲突副本）')) {
      checks[VaultCheck.conflictCopy]!.add(a.id);
    }
  }
  return checks;
}
