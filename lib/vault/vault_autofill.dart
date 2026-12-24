part of 'vault.dart';

/// Native autofill providers can read this encrypted projection while Flutter is
/// stopped. Only the selected login fields are encrypted into the projection.
extension AutoFillVault on VaultController {
  Future<void> refreshAutoFill() => _run((_) async {
    // The user may have enabled the provider since the previous publication.
    _autoFillView = null;
    _autoFillDigest = null;
  });

  bool _invalidatesAutoFill(_Disk next) {
    final current = _state;
    if (current == null) return false;
    if (current.header.payload != next.header.payload ||
        current.biometric != next.biometric) {
      return true;
    }
    return _accounts.any(
      (account) =>
          current.records[account.id]?.payload !=
          next.records[account.id]?.payload,
    );
  }

  Future<void> _clearAutoFill() async {
    _autoFillView = null;
    _autoFillDigest = null;
    // Invalidate previously usable credentials before replacing a password,
    // deleting an account, or committing a different vault.
    await _autoFill?.invokeMethod<void>('clear');
    _autoFillDigest = 'empty';
  }

  Future<void> _refreshAutoFill() async {
    final bridge = _autoFill;
    if (bridge == null || !_initialized) return;
    final disk = _state;
    final key = _key;
    try {
      if (disk == null || _pendingImport) {
        if (_autoFillDigest != 'empty') await _clearAutoFill();
        return;
      }
      if (key == null) return;
      final accounts = _accounts;
      if (identical(accounts, _autoFillView) &&
          _autoFillHeader == disk.header.payload &&
          _autoFillBiometric == disk.biometric) {
        return;
      }

      final credentials = [
        for (final a in accounts)
          if (a.website.trim().isNotEmpty &&
              a.username.trim().isNotEmpty &&
              a.password.isNotEmpty)
            {
              'id': a.id,
              'host': a.website.trim(),
              'username': a.username,
              'password': a.password,
              'label': a.label,
            },
      ]..sort((a, b) => a['id']!.compareTo(b['id']!));
      final encoded = utf8.encode(jsonEncode(credentials));
      final fingerprint = digest.sha256.convert(encoded).toString();
      final passChanged = _autoFillHeader != disk.header.payload;
      if (fingerprint != _autoFillDigest ||
          passChanged ||
          _autoFillBiometric != disk.biometric) {
        final keys = disk.keys;
        final payload = await _seal(key, encoded, '${disk.id}/autofill-v1');
        if (!identical(_key, key) || _pendingImport) return;
        await bridge.invokeMethod<void>('publish', {
          'snapshot': Uint8List.fromList(
            utf8.encode(
              jsonEncode({
                'version': 1,
                'id': disk.id,
                'salt': keys['salt'],
                'rounds': keys['rounds'],
                'pass': keys['pass'],
                'biometric': disk.biometric,
                'payload': payload,
              }),
            ),
          ),
          'identities': [
            for (final a in credentials)
              {
                'id': '${disk.id}/${a['id']}',
                'host': a['host'],
                'username': a['username'],
              },
          ],
        });
        if (!identical(_key, key) || _pendingImport) return;
        _autoFillDigest = fingerprint;
      }
      _autoFillHeader = disk.header.payload;
      _autoFillBiometric = disk.biometric;
      _autoFillView = accounts;
      autoFillError = null;
    } on PlatformException {
      autoFillError = '自动填充尚未更新。请打开秘箱设置中的「系统自动填充」重试。';
    } on MissingPluginException {
      autoFillError = '这个安装包未连接自动填充扩展。';
    } on StateError {
      if (identical(key, _key)) rethrow;
    }
  }
}
