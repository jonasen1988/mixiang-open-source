import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import '../vault/vault.dart';

/// Only the fields actually displayed on the Home Screen leave the vault.
Map<String, Object> expiryWidgetSnapshot(Iterable<VaultAccount> accounts) {
  final rows = <({String account, String asset, Map<String, Object> fields})>[];
  for (final account in accounts) {
    void add(String assetId, String name, DateTime? date, bool dayOnly) {
      if (date == null) return;
      final isAccount = assetId.isEmpty;
      final title = name.trim();
      rows.add((
        account: account.id,
        asset: assetId,
        fields: {
          'kind': isAccount ? 'account' : 'asset',
          'title': title.isEmpty ? (isAccount ? '账户' : '资产') : title,
          'platform': account.platform,
          if (dayOnly)
            'day': date.toIso8601String().split('T').first
          else
            'at': date.millisecondsSinceEpoch,
        },
      ));
    }

    add('', account.label, account.expiresAt, account.expiryDateOnly);
    for (final asset in account.assets) {
      add(asset.id, asset.name, asset.expiresAt, asset.expiryDateOnly);
    }
  }
  // Identifiers order otherwise identical entries consistently, but are
  // deliberately omitted from the shared file and platform channel.
  rows.sort((a, b) {
    final order = a.account.compareTo(b.account);
    return order == 0 ? a.asset.compareTo(b.asset) : order;
  });
  return {
    'version': 1,
    'items': [for (final row in rows) row.fields],
  };
}

typedef _Snapshot = ({
  String? vaultId,
  String digest,
  Map<String, Object>? data,
});

class ExpiryWidgetPublisher {
  ExpiryWidgetPublisher(
    this.vault, {
    this.channel = const OptionalMethodChannel('vault/expiry-widget'),
  }) {
    vault.addListener(refresh);
    refresh();
  }

  final VaultController vault;
  final MethodChannel channel;
  String? _lastVaultId, _lastDigest;
  _Snapshot? _pending;
  bool _writing = false, _disposed = false;

  // The on-disk projection can change independently of the in-memory digest.
  // On return, let iOS verify it once, now or on the next vault unlock.
  void resume() {
    _lastDigest = null;
    refresh();
  }

  void refresh() {
    if (_disposed || !vault.initialized) return;
    if (!vault.hasVault || vault.pendingImport) {
      _pending = (vaultId: null, digest: 'clear', data: null);
    } else if (vault.unlocked) {
      final data = expiryWidgetSnapshot(vault.accounts);
      _pending = (
        vaultId: vault.navigationVaultId,
        digest: sha256.convert(utf8.encode(jsonEncode(data))).toString(),
        data: data,
      );
    } else {
      // Locking only destroys the live in-app library. The last published
      // deadlines must still roll over at midnight while the app is locked.
      return;
    }
    if (!_writing) unawaited(_drain());
  }

  Future<void> _drain() async {
    _writing = true;
    try {
      while (!_disposed && _pending != null) {
        final next = _pending!;
        _pending = null;
        if (next.digest == _lastDigest && next.vaultId == _lastVaultId) {
          continue;
        }
        try {
          if (_lastVaultId != null &&
              next.data != null &&
              next.vaultId != _lastVaultId) {
            await channel.invokeMethod<void>('clear');
            _lastVaultId = null;
            _lastDigest = 'clear';
            if (_disposed || _pending != null) continue;
          }
          if (next.data == null) {
            await channel.invokeMethod<void>('clear');
          } else {
            await channel.invokeMethod<void>('publish', next.data);
          }
          _lastVaultId = next.vaultId;
          _lastDigest = next.digest;
        } on PlatformException {
          // For example, protected App Group files can be unavailable during a
          // device lock. The next unlock or foreground refresh retries.
          _lastDigest = null;
        } on MissingPluginException {
          _lastDigest = null;
        }
      }
    } finally {
      _writing = false;
    }
  }

  void dispose() {
    _disposed = true;
    _pending = null;
    vault.removeListener(refresh);
  }
}
