part of 'vault.dart';

String? _directNoteLock(_VaultItem? item) => switch (item) {
  VaultNote(:final lockHash) || VaultNoteFolder(:final lockHash) => lockHash,
  _ => null,
};

/// Preserve a folder's protection as an individual lock when a note leaves it.
/// A newly saved note inherits its destination folder, even if an older editor
/// did not attach a verifier to its draft.
VaultNote _retainNoteProtection(
  VaultNote edit,
  VaultNote? current,
  Map<String, _VaultItem> items,
) {
  final original = current ?? edit;
  var own = original.lockHash;
  if (original.folderId != edit.folderId) {
    own ??=
        original.folderLockHash ?? _directNoteLock(items[original.folderId]);
  }
  final inherited = _directNoteLock(items[edit.folderId]);
  if (inherited == null) own ??= original.folderLockHash;
  return edit._protectedBy(own, inherited);
}

/// Conflict copies and older snapshots must not reveal a protected version.
_VaultItem? _preserveNoteLock(_VaultItem? item, _VaultItem? protected) {
  if (item is VaultNote && protected is VaultNote) {
    final direct = protected.lockHash ?? item.lockHash;
    if (protected.folderId == item.folderId) {
      return item._protectedBy(
        direct,
        item.folderLockHash ?? protected.folderLockHash,
      );
    }
    return item._protectedBy(
      direct ?? protected.folderLockHash,
      item.folderLockHash,
    );
  }
  if (item is VaultNoteFolder &&
      protected is VaultNoteFolder &&
      protected.lockHash != null &&
      protected.lockHash != item.lockHash) {
    return VaultNoteFolder(
      id: item.id,
      name: item.name,
      lockHash: protected.lockHash,
    );
  }
  return item;
}

extension _NoteLocks on VaultController {
  _VaultItem _requireNoteItem(String id) {
    if (!unlocked) {
      throw const VaultException('请先解锁密码库。');
    }
    final item = _items[id];
    if (item is! VaultNote && item is! VaultNoteFolder) {
      throw const VaultException('找不到此备忘录或文件夹。');
    }
    return item!;
  }

  /// Uses the same authenticated key envelope as a master password change.
  /// A biometric session key alone is never accepted for administrative actions.
  Future<SecretKey> _verifiedMasterKey(String password, int generation) async {
    if (!unlocked) {
      throw const VaultException('请先解锁密码库。');
    }
    const incorrect = VaultException('当前主密码不正确。');
    if (password.isEmpty) throw incorrect;
    final keys = _disk.keys;
    final SecretKey verified;
    try {
      verified = await _unwrapPassword(password, keys);
    } on SecretBoxAuthenticationError {
      throw incorrect;
    }
    try {
      await _verifyHeader(verified, keys);
      _checkGeneration(generation);
      return verified;
    } catch (_) {
      verified.destroy();
      rethrow;
    }
  }

  // Each lock uses a new 128-bit salt and PBKDF2-HMAC-SHA256. The verifier is
  // vault-specific, but can move with a conflict copy or a detached child.
  Future<Mac> _noteVerifier(String password, String salt) async {
    final key = await _derive(password, {'salt': salt, 'rounds': _rounds});
    try {
      return await Hmac.sha256().calculateMac(
        utf8.encode('mixiang-note-lock-v1/${_disk.id}'),
        secretKey: key,
      );
    } finally {
      key.destroy();
    }
  }

  Future<bool> _checkNotePassword(String? hash, String? password) async {
    if (hash == null || password == null || password.isEmpty) return false;
    final fields = hash.split('.');
    if (fields.length != 3 || fields.first != 'v1') return false;
    final actual = await _noteVerifier(password, fields[1]);
    // Mac equality compares the verifier bytes in constant time.
    return actual == Mac(base64.decode(fields[2]));
  }

  Future<void> _setNotePassword(
    String id,
    String? password,
    String? currentPassword,
    int generation,
  ) async {
    final item = _requireNoteItem(id);
    final before = _directNoteLock(item);
    if (before != null && !await _checkNotePassword(before, currentPassword)) {
      throw const VaultException('当前独立密码不正确。', code: 'note_password_incorrect');
    }
    _checkGeneration(generation);
    if (password == null && before == null) return;
    if (password != null && password.isEmpty) {
      throw const VaultException('请输入独立密码。');
    }
    String? hash;
    if (password != null) {
      final salt = base64.encode(_randomBytes(16));
      final verifier = await _noteVerifier(password, salt);
      hash = 'v1.$salt.${base64.encode(verifier.bytes)}';
    }
    _checkGeneration(generation);
    final disk = _disk.copy();
    final key = _unlockedKey;
    if (item is VaultNote) {
      final updated = item._protectedBy(hash, item.folderLockHash);
      disk.records[id] = await _encryptItem(disk, key, id, updated);
    } else if (item is VaultNoteFolder) {
      final updated = VaultNoteFolder(id: id, name: item.name, lockHash: hash);
      disk.records[id] = await _encryptItem(disk, key, id, updated);
      // Include Recently Deleted. A peer may receive the folder tombstone
      // before a child is restored, moved, or synced.
      for (final note in _notes.where((n) => n.folderId == id)) {
        final child = note._protectedBy(note.lockHash, hash);
        disk.records[note.id] = await _encryptItem(disk, key, note.id, child);
      }
    }
    await _publish(disk, key, generation);
  }

  Future<void> _setSearchGrant(
    bool value,
    String password,
    int generation,
  ) async {
    final verified = await _verifiedMasterKey(password, generation);
    try {
      if (value == _searchLockedNotes) return;
      final disk = _disk.copy();
      disk.noteSearchGrant = value
          ? await _seal(verified, [1], '${disk.id}/note-search-v1')
          : null;
      await _publish(disk, verified, generation);
    } finally {
      verified.destroy();
    }
  }

  Future<void> _clearNotePasswords(String password, int generation) async {
    final verified = await _verifiedMasterKey(password, generation);
    try {
      final disk = _disk.copy();
      for (final folder in _noteFolders.where((f) => f.lockHash != null)) {
        final unlocked = VaultNoteFolder(id: folder.id, name: folder.name);
        disk.records[folder.id] = await _encryptItem(
          disk,
          verified,
          folder.id,
          unlocked,
        );
      }
      for (final note in _notes.where(isNoteProtected)) {
        final unlocked = note._protectedBy(null, null);
        disk.records[note.id] = await _encryptItem(
          disk,
          verified,
          note.id,
          unlocked,
        );
      }
      await _publish(disk, verified, generation);
    } finally {
      verified.destroy();
    }
  }
}
