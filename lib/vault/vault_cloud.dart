part of 'vault.dart';

const _qiniuPrefix = 'qiniu/';

List<VaultBackup> _listedBackups(List<dynamic> rows, {String prefix = ''}) {
  final backups = <VaultBackup>[];
  for (final row in rows) {
    if (row is! Map || row['id'] is! String || row['createdAt'] is! String) {
      throw const VaultException('备份列表格式有误。');
    }
    final id = row['id'] as String;
    final date = DateTime.tryParse(row['createdAt'] as String);
    if (id.isEmpty || date == null) throw const VaultException('备份版本信息无效。');
    backups.add(VaultBackup('$prefix$id', date.toLocal()));
  }
  return backups..sort((a, b) => b.createdAt.compareTo(a.createdAt));
}

class QiniuRemovalWarning extends VaultException {
  QiniuRemovalWarning._(this._state, int count)
    : super(
        tr(
          '本机会从七牛云备份中移除 $count 个项目。若这是误删，请取消并先浏览原备份。继续后原备份将无法找回。',
          'This backup would remove $count items from Qiniu. Cancel and review the existing backup if this was unintentional. Continuing replaces the original backup.',
        ),
        code: 'qiniu_removals',
      );

  final String _state;
}

Set<String> _backupItemIds(Iterable<_VaultItem> items) {
  final ids = <String>{};
  for (final item in items) {
    if (item is VaultPlatform ||
        item is VaultAccount ||
        item is VaultNoteFolder ||
        item is VaultNote && item.deletedAt == null) {
      ids.add(item.id);
    }
    if (item is VaultAccount) {
      for (final asset in item.assets) {
        ids.add('account/${item.id}/${asset.id}');
      }
    }
  }
  return ids;
}

extension _Cloud on VaultController {
  Future<String> _account() async {
    final account = await _bridge.invokeMethod<String>('cloudAccount');
    if (account == null || account.isEmpty) {
      throw const VaultException('请先登录 iCloud。');
    }
    final known = _state?.cloudAccount;
    if (known != null && known != account) {
      throw const VaultException('此密码库已关联其他 iCloud 账户，请切换回原账户。');
    }
    return account;
  }

  Future<Map<String, _Record>> _remote(String account) async {
    final rows = await _bridge.invokeListMethod<dynamic>('cloudList', {
      'account': account,
    });
    if (rows == null) throw const VaultException('未能读取 iCloud 记录。');
    return {
      for (final row in rows.cast<Map>())
        row['id'] as String: _Record(
          row['payload'] as String,
          version: row['version'] as String,
          dirty: false,
        ),
    };
  }

  Future<void> _unlockFromHeader(String password, int generation) async {
    if (!canUnlockWithCloudPassword) {
      throw const VaultException('此设备尚未同步密码库，请使用本机主密码或恢复密钥。');
    }
    final disk = _disk.copy();
    final account = await _account();
    final row = await _bridge.invokeMapMethod<String, dynamic>('cloudHeader', {
      'account': account,
    });
    if (row == null || row['id'] != 'header') {
      throw const VaultException('iCloud 中没有此密码库的解锁信息。');
    }
    final remote = _Record(
      row['payload'] as String,
      version: row['version'] as String,
      dirty: false,
    );
    final localKeys = disk.keys;
    final cloudKeys = jsonDecode(remote.payload) as Map<String, dynamic>;
    _checkFormat(cloudKeys);
    if (cloudKeys['id'] != disk.id) throw const VaultException('云端密码库与本机不匹配。');
    final localRevision = localKeys['revision'] as int;
    final cloudRevision = cloudKeys['revision'] as int;
    if (remote.payload != disk.header.payload &&
        cloudRevision <= localRevision) {
      throw const VaultException('云端没有更新的解锁信息，请使用本机主密码或恢复密钥。');
    }
    _checkGeneration(generation);
    final key = await _unwrapPassword(password, cloudKeys);
    try {
      // Authenticate the candidate vault key against the existing local header.
      // Activating then verifies the downloaded header and all local accounts
      // before writing it. Unsynced entries retain their change tags.
      await _verifyHeader(key, localKeys);
      disk.header = remote;
      await _activate(disk, key, generation);
    } finally {
      if (!identical(_key, key)) key.destroy();
    }
  }

  Future<void> _bootstrapCloud(int generation) async {
    _requireEmpty();
    final account = await _account();
    final values = await _remote(account);
    final header = values.remove('header');
    if (header == null) throw const VaultException('此 iCloud 账户尚未同步过密码库。');
    final disk = _Disk(header, _accountRecords(values), cloudAccount: account);
    _checkFormat(disk.keys);
    _checkGeneration(generation);
    _stageImport(disk);
  }

  Map<String, _Record> _accountRecords(Map<String, _Record> remote) => {
    for (final entry in remote.entries)
      if (entry.key.startsWith('record-')) entry.key.substring(7): entry.value,
  };

  Future<_Record> _upload(String account, String id, _Record record) async {
    final row = await _bridge.invokeMapMethod<String, dynamic>('cloudPut', {
      'account': account,
      'id': id,
      'payload': record.payload,
      'version': record.version,
    });
    if (row == null ||
        row['id'] != id ||
        row['payload'] != record.payload ||
        row['version'] is! String) {
      throw const VaultException('iCloud 未确认写入，请重试同步。');
    }
    return _Record(
      record.payload,
      version: row['version'] as String,
      dirty: false,
    );
  }

  Future<void> _mergeRecords(
    _Disk disk,
    SecretKey key,
    Map<String, _Record> remote,
  ) async {
    for (final entry in remote.entries) {
      final id = entry.key;
      final server = entry.value;
      final local = disk.records[id];
      if (local == null || !local.dirty || local.payload == server.payload) {
        disk.records[id] = server;
        continue;
      }
      if (local.version == server.version) continue;
      // Both devices edited the same base. Keep a delete on the original ID
      // regardless of arrival order, preserving the concurrent live account.
      final localItem = await _decryptItem(disk, key, id, local);
      final serverItem = await _decryptItem(disk, key, id, server);
      if (localItem is VaultAccount &&
          serverItem is VaultAccount &&
          local.basePayload != null &&
          !localItem._sameContent(serverItem)) {
        final base = await _decryptItem(
          disk,
          key,
          id,
          _Record(local.basePayload!),
        );
        if (base is VaultAccount) {
          final merged = _mergeAccountAssets(base, [localItem, serverItem]);
          if (merged != null) {
            disk.records[id] = server;
            if (!merged._sameContent(serverItem)) {
              disk.records[id] = await _encryptItem(disk, key, id, merged);
            }
            continue;
          }
        }
      }
      final localWins = _mergePriority(localItem) > _mergePriority(serverItem);
      final losing = localWins ? serverItem : localItem;
      final winning = localWins ? localItem : serverItem;
      final source = localWins ? server : local;
      disk.records[id] = localWins ? server.edited(local.payload) : server;
      if (_directNoteLock(winning) == null) {
        final protected = _preserveNoteLock(winning, losing);
        if (!identical(protected, winning)) {
          disk.records[id] = await _encryptItem(disk, key, id, protected);
        }
      }
      final preserved =
          losing is _CopyableItem &&
              _mergePriority(losing) > 0 &&
              _mergeContent(localItem) != _mergeContent(serverItem)
          ? losing
          : null;
      if (preserved != null) {
        final copyId = _conflictCopyId('cloudkit/$id/${_hash(source.payload)}');
        // Other devices can concurrently preserve the same server revision.
        // Respect an existing copy, including a user's subsequent deletion.
        if (disk.records.containsKey(copyId) || remote.containsKey(copyId)) {
          continue;
        }
        final copy = preserved._conflictCopy(copyId);
        final protected = _directNoteLock(copy) == null
            ? _preserveNoteLock(copy, winning)
            : copy;
        disk.records[copy.id] = await _encryptItem(
          disk,
          key,
          copy.id,
          protected,
        );
      }
    }
  }

  bool _matchesRemote(_Record? local, _Record? server) =>
      local != null &&
      server != null &&
      !local.dirty &&
      local.version == server.version &&
      local.payload == server.payload;

  Future<void> _synchronize(int generation) async {
    final key = _unlockedKey;
    final account = await _account();
    var passwordConflict = false;
    for (var attempt = 0; attempt < 3; attempt++) {
      _checkGeneration(generation);
      final values = await _remote(account);
      final serverHeader = values.remove('header');
      final remoteAccounts = _accountRecords(values);
      if (_disk.cloudAccount == account &&
          _matchesRemote(_disk.header, serverHeader) &&
          _disk.records.length == remoteAccounts.length &&
          _disk.records.entries.every(
            (entry) => _matchesRemote(entry.value, remoteAccounts[entry.key]),
          )) {
        return;
      }
      final disk = _disk.copy()..cloudAccount = account;
      if (serverHeader == null && values.isNotEmpty) {
        throw const VaultException('iCloud 密码库缺少解锁信息，请从快照恢复。');
      }
      if (serverHeader == null) {
        // A cleared CloudKit zone has no usable change tags. Republish locally
        // authenticated entries, including retained deletion markers.
        disk.header = _Record(disk.header.payload);
        disk.records.updateAll((_, record) => _Record(record.payload));
      } else {
        final serverKeys =
            jsonDecode(serverHeader.payload) as Map<String, dynamic>;
        if (serverKeys['id'] != disk.id) {
          throw const VaultException('此 iCloud 账户已有另一个密码库。两个密码库均已保留。');
        }
        await _verifyHeader(key, serverKeys);
        final local = disk.header;
        if (!local.dirty || local.payload == serverHeader.payload) {
          disk.header = serverHeader;
        } else if (local.version != serverHeader.version) {
          final localRevision = disk.keys['revision'] as int? ?? 1;
          final serverRevision = serverKeys['revision'] as int? ?? 1;
          if (localRevision > serverRevision) {
            disk.header = _Record(local.payload, version: serverHeader.version);
          } else {
            passwordConflict = true;
            disk.header = serverHeader;
          }
        }
      }
      await _mergeRecords(disk, key, remoteAccounts);
      // Normally deletions are authenticated tombstones. If an individual
      // record disappeared externally, republish its last local version.
      for (final id in disk.records.keys.toList()) {
        final record = disk.records[id]!;
        if (!remoteAccounts.containsKey(id) && record.version != null) {
          disk.records[id] = _Record(record.payload);
        }
      }
      // Persist conflict copies and verify downloaded ciphertext before issuing
      // any writes. Exact payload comparison makes interrupted uploads idempotent.
      await _publish(disk, key, generation);
      final acknowledged = disk.copy();
      try {
        if (disk.header.dirty) {
          _checkGeneration(generation);
          acknowledged.header = await _upload(account, 'header', disk.header);
        }
        for (final entry in disk.records.entries.where((e) => e.value.dirty)) {
          _checkGeneration(generation);
          acknowledged.records[entry.key] = await _upload(
            account,
            'record-${entry.key}',
            entry.value,
          );
        }
        await _store(acknowledged);
        _checkGeneration(generation);
        if (passwordConflict) {
          throw const VaultException('已完成账户同步。其他设备也更新了主密码，本机已采用云端主密码。');
        }
        return;
      } on PlatformException catch (error) {
        if (error.code != 'conflict') rethrow;
      }
    }
    throw const VaultException('其他设备正在编辑密码库。本地更改已保留，请稍后再次同步。');
  }

  Future<List<dynamic>> _qiniuRows(int generation) async {
    final rows = await _bridge.invokeListMethod<dynamic>('qiniuBackupList', {
      'config': _qiniuArgs,
      if (unlocked) 'vaultId': _disk.id,
    });
    _checkGeneration(generation);
    if (rows == null) {
      throw VaultException(tr('未能读取七牛云备份列表。', 'Could not list Qiniu backups.'));
    }
    return rows;
  }

  Future<String> _readQiniu(String id) async {
    final raw = await _bridge.invokeMethod<String>('qiniuBackupRead', {
      'config': _qiniuArgs,
      'id': id,
    });
    if (raw == null) {
      throw VaultException(tr('在七牛云中未找到此备份。', 'Qiniu backup not found.'));
    }
    return raw;
  }

  Future<List<VaultBackup>> _qiniuBackups(int generation) async {
    final rows = await _qiniuRows(generation);
    final backups = _listedBackups(rows, prefix: _qiniuPrefix);
    if (!unlocked || backups.length < 2) return backups;
    // Concurrent writers or an interrupted upload can leave more than one
    // object. Listing can clean exact duplicates, never a distinct snapshot.
    final etag = rows.first['etag'];
    if (etag is! String || rows.any((row) => row['etag'] != etag)) {
      return [
        for (final b in backups)
          VaultBackup(
            b.id,
            b.createdAt,
            notice: tr(
              '有多个不同版本。请先同步各设备，再创建新备份。',
              'Multiple versions found. Sync your devices before backing up again.',
            ),
          ),
      ];
    }
    final latest = backups.first;
    final id = latest.id.substring(_qiniuPrefix.length);
    final raw = await _readQiniu(id);
    final key = _unlockedKey;
    final snapshot = await _authenticateSnapshot(_decodeSnapshot(raw), key);
    await _readLibrary(snapshot, key);
    _checkGeneration(generation);
    try {
      final witness = _hash(raw);
      await _bridge.invokeMethod<void>('qiniuBackupPrune', {
        'config': _qiniuArgs,
        'id': id,
        'payload': raw,
        'replacing': {
          for (final b in backups.skip(1))
            b.id.substring(_qiniuPrefix.length): witness,
        },
      });
    } on PlatformException {
      _checkGeneration(generation);
      return [
        VaultBackup(
          latest.id,
          latest.createdAt,
          notice: tr(
            '最新备份已校验。部分重复备份尚未清理，下次打开时会重试。',
            'Backup verified. Duplicate cleanup will retry next time.',
          ),
        ),
      ];
    }
    _checkGeneration(generation);
    return [latest];
  }

  // A newer upload time is not proof of newer data. Every changed record
  // must be accounted for by a locally witnessed backup or a verified sync
  // ancestor. Unknown records (including tombstones) block replacement.
  Future<bool> _coversQiniu(_Disk old, SecretKey key, String witness) async {
    final disk = _disk;
    if ((old.keys['revision'] as int) > (disk.keys['revision'] as int)) {
      return false;
    }
    if (old.keys['revision'] == disk.keys['revision'] &&
        old.header.payload != disk.header.payload) {
      return false;
    }
    if (!old.records.keys.every(disk.records.containsKey)) return false;
    if (disk.qiniuWitness == witness) return true;
    Set<(String, String)>? history;
    for (final entry in old.records.entries) {
      final id = entry.key;
      final record = disk.records[id]!;
      final prior = entry.value.payload;
      if (prior == record.payload || prior == record.basePayload) continue;
      if (disk.folderNodes.isNotEmpty) {
        if (history == null) {
          final graph = _FolderGraph.read(
            disk.folderNodes,
            expectedVault: disk.id,
          );
          graph.verify(await _folderSigner(key));
          history = {
            for (final node in graph.nodes.values)
              if (node.payload case final payload?) (node.slot, payload),
          };
        }
        if (history.contains(('record-$id', prior))) continue;
      }
      // Equivalent records can have different nonces after a merge or restore.
      final previous = await _decryptItem(old, key, id, entry.value);
      if (_mergeContent(previous) != _mergeContent(_items[id])) return false;
    }
    return true;
  }

  Future<void> _writeQiniu(
    int generation, [
    QiniuRemovalWarning? review,
  ]) async {
    final config = _qiniuArgs;
    final key = _unlockedKey;
    final rows = await _qiniuRows(generation);
    final replacing = <String, String>{};
    final local = _backupItemIds(_items.values);
    final removed = <String>{};
    for (final backup in _listedBackups(rows)) {
      _checkGeneration(generation);
      final raw = await _readQiniu(backup.id);
      final snapshot = await _authenticateSnapshot(_decodeSnapshot(raw), key);
      final witness = _hash(raw);
      if (!await _coversQiniu(snapshot, key, witness)) {
        throw VaultException(
          tr(
            '七牛云备份含有本机尚未确认的更改，已阻止覆盖。请先同步各设备或从备份恢复缺失内容。',
            'The Qiniu backup contains changes this device has not seen. Sync all devices or restore missing data before replacing it.',
          ),
          code: 'qiniu_conflict',
        );
      }
      final library = await _readLibrary(snapshot, key);
      removed.addAll(_backupItemIds(library.items.values).difference(local));
      replacing[backup.id] = witness;
    }
    if (removed.length >= 2 || review != null) {
      // A confirmation authorizes only the exact reviewed local and remote
      // revisions, never a different pending upload after another sync.
      final state = _hash(
        jsonEncode([
          generation,
          replacing,
          _disk.header.payload,
          for (final row in _disk.records.entries)
            [row.key, _hash(row.value.payload)],
        ]),
      );
      if (review?._state != state) {
        if (removed.length < 2) {
          throw VaultException(
            tr(
              '备份内容已变化，请重新发起。',
              'Backup contents changed. Start the backup again.',
            ),
          );
        }
        throw QiniuRemovalWarning._(state, removed.length);
      }
    }
    final payload = await _encodeSnapshot(_disk, key);
    _checkGeneration(generation);
    try {
      await _bridge.invokeMethod<void>('qiniuBackupWrite', {
        'config': config,
        'payload': payload,
        'replacing': replacing,
      });
    } on PlatformException catch (error) {
      if (error.code != 'qiniu_conflict') rethrow;
      throw VaultException(
        tr(
          '七牛云备份已变化，未清理旧版本。请同步各设备后重试。',
          'Qiniu backups changed. Previous versions were kept. Sync your devices and retry.',
        ),
        code: error.code,
      );
    }
    _checkGeneration(generation);
    await _store(
      _disk.copy()..qiniuWitness = _hash(payload),
      generation: generation,
    );
  }

  Future<String> _encodeManifest(_Disk disk, SecretKey key) async {
    // Immutable audio parts may still be needed by an offline edit. Only
    // audio referenced by a current note is included in a new backup.
    final audio = {
      for (final note in _notes)
        for (final clip in note.voiceClips) ...clip._partIds,
    };
    final manifest = {
      for (final entry in disk.records.entries)
        if (!_isInstallationSeed(_items[entry.key]) &&
            (_items[entry.key] is! _VoicePart || audio.contains(entry.key)))
          entry.key: entry.value.payload,
    };
    return _seal(key, utf8.encode(jsonEncode(manifest)), '${disk.id}/snapshot');
  }

  Future<String> _encodeSnapshot(_Disk disk, SecretKey key) async {
    return jsonEncode({
      'format': 1,
      'header': disk.header.payload,
      'body': await _encodeManifest(disk, key),
    });
  }

  Future<bool> _exportBackupFile(int generation) async {
    final payload = await _encodeSnapshot(_disk, _unlockedKey);
    _checkGeneration(generation);
    return await _bridge.invokeMethod<bool>('backupExport', {
          'payload': payload,
        }) ==
        true;
  }

  Future<String?> _pickBackupFile(int generation) async {
    _selectedBackup = null;
    final raw = await _bridge.invokeMethod<String>('backupPick');
    _checkGeneration(generation);
    if (raw == null) return null;
    final snapshot = _decodeSnapshot(raw);
    final id = 'picked/${VaultAccount.newId()}';
    _selectedBackup = (id: id, snapshot: snapshot);
    return id;
  }

  Future<void> _createSnapshot(int generation) async {
    final key = _unlockedKey;
    final disk = _disk.copy();
    final identity = await _fileIdentity(_FileReplica.documents);
    final payload = await _encodeSnapshot(disk, key);
    _checkGeneration(generation);
    await _bridge.invokeMethod<dynamic>('backupWrite', {
      'identity': identity,
      'payload': payload,
    });
    if (disk.documentsIdentity == null) {
      disk.documentsIdentity = identity;
      await _store(disk);
    }
  }

  Future<List<VaultBackup>> _backups(int generation) async {
    final identity = await _fileIdentity(_FileReplica.documents);
    final items = await _bridge.invokeListMethod<dynamic>('backupList', {
      'identity': identity,
    });
    if (items == null) throw const VaultException('未能读取 iCloud 备份列表。');
    _checkGeneration(generation);
    return _listedBackups(items);
  }

  _Disk _decodeSnapshot(String raw, {String? documentsIdentity}) {
    final envelope = jsonDecode(raw);
    if (envelope is! Map<String, dynamic>) {
      throw const VaultException('请选择有效的保险箱备份文件。');
    }
    _checkFormat(envelope);
    final header = envelope['header'];
    final body = envelope['body'];
    if (header is! String || body is! String || body.isEmpty) {
      throw const VaultException('备份文件缺少加密数据。');
    }
    final keys = jsonDecode(header);
    if (keys is! Map<String, dynamic>) throw const VaultException('备份解锁信息无效。');
    _checkFormat(keys);
    if (keys['rounds'] != _rounds ||
        keys['revision'] is! int ||
        ![
          'id',
          'auth',
          'pass',
          'recovery',
          'salt',
        ].every((field) => keys[field] is String)) {
      throw const VaultException('无法读取此备份的解锁信息。');
    }
    return _Disk(
      _Record(header),
      {},
      documentsIdentity: documentsIdentity,
      pendingSnapshot: body,
    );
  }

  Future<_Disk> _snapshotEnvelope(String id) async {
    if (id.startsWith('local/')) {
      if (restorePointId != id) {
        throw VaultException(
          tr(
            '本机恢复点已变化，请重新选择。',
            'The local restore point changed. Select it again.',
          ),
        );
      }
      return _Disk(_disk.header, {}, pendingSnapshot: _disk.restorePoint);
    }
    if (id.startsWith(_qiniuPrefix)) {
      final raw = await _readQiniu(id.substring(_qiniuPrefix.length));
      return _decodeSnapshot(raw)..qiniuWitness = _hash(raw);
    }
    if (id.startsWith('picked/')) {
      final selected = _selectedBackup;
      if (selected == null || selected.id != id) {
        throw const VaultException('请重新选择备份文件。');
      }
      return selected.snapshot.copy();
    }
    final identity = await _fileIdentity(_FileReplica.documents);
    final raw = await _bridge.invokeMethod<String>('backupRead', {
      'identity': identity,
      'id': id,
    });
    if (raw == null) throw const VaultException('未找到备份文件。');
    return _decodeSnapshot(raw, documentsIdentity: identity);
  }

  Future<Map<String, _Record>> _snapshotRecords(
    _Disk disk,
    SecretKey key,
    String body,
  ) async {
    final clear = await _open(key, body, '${disk.id}/snapshot');
    final records = jsonDecode(utf8.decode(clear)) as Map<String, dynamic>;
    return records.map((id, cipher) => MapEntry(id, _Record(cipher as String)));
  }

  Future<_Disk> _loadSnapshot(String id, SecretKey key) async {
    return _authenticateSnapshot(await _snapshotEnvelope(id), key);
  }

  Future<_Disk> _authenticateSnapshot(_Disk snapshot, SecretKey key) async {
    if (snapshot.id != _disk.id) throw const VaultException('此备份属于另一个密码库。');
    await _verifyHeader(key, snapshot.keys);
    snapshot.records.addAll(
      await _snapshotRecords(snapshot, key, snapshot.pendingSnapshot!),
    );
    snapshot.pendingSnapshot = null;
    return snapshot;
  }

  Future<void> _bootstrapSnapshot(
    int generation,
    String id,
    int attempt,
  ) async {
    _requireEmpty();
    final snapshot = await _snapshotEnvelope(id);
    _checkGeneration(generation);
    if (attempt != _importGeneration) {
      throw const VaultException('已取消恢复备份。', code: 'import_cancelled');
    }
    _stageImport(snapshot, fromQiniu: id.startsWith(_qiniuPrefix));
    _selectedBackup = null;
  }

  Future<void> _restoreSnapshot(
    int generation,
    String id,
    String? accountId,
    String? assetId,
    String? noteId,
    bool asCopy,
  ) async {
    if ((accountId == null && noteId == null && asCopy) ||
        (accountId != null && noteId != null) ||
        (accountId == null && assetId != null)) {
      throw const VaultException('请选择一个要恢复的项目。');
    }
    final key = _unlockedKey;
    final snapshot = await _loadSnapshot(id, key);
    final disk = _disk.copy();
    disk.documentsIdentity ??= snapshot.documentsIdentity;
    final library = await _readLibrary(snapshot, key);
    final restored = Map.of(library.items);
    final Set<String> ids;
    if (noteId != null) {
      final note = restored[noteId];
      if (note is! VaultNote) throw const VaultException('此备份中没有该备忘录。');
      _checkRecordType<VaultNote>(noteId);
      final target = asCopy ? VaultNote.newId() : noteId;
      if (asCopy) {
        final copy = note.copyWith(
          id: target,
          title: note.title + tr('（恢复副本）', ' (Restored copy)'),
        );
        restored[target] = _preserveNoteLock(copy, _items[noteId])!;
      }
      ids = {target, for (final clip in note.voiceClips) ...clip._partIds};
      if (note.folderId case final folder?) {
        _checkRecordType<VaultNoteFolder>(folder);
        if (!_items.containsKey(folder)) ids.add(folder);
      }
    } else if (accountId != null) {
      final account = restored[accountId];
      if (account is! VaultAccount) throw const VaultException('此备份中没有该账户。');
      _checkRecordType<VaultAccount>(accountId);
      final target = asCopy && assetId == null
          ? VaultAccount.newId()
          : accountId;
      ids = {target};
      if (assetId != null) {
        final current = _items[accountId];
        if (current is! VaultAccount) {
          throw VaultException(
            tr(
              '本机已无此账户，请先恢复整个账户。',
              'This account no longer exists. Restore the account first.',
            ),
          );
        }
        final matches = account.assets.where((a) => a.id == assetId);
        final assets = current.assets.toList();
        if (matches.length != 1 ||
            assets.where((a) => a.id == assetId).length > 1) {
          throw VaultException(
            tr('未找到唯一匹配的资产。', 'Could not identify a unique asset to restore.'),
          );
        }
        final index = assets.indexWhere((a) => a.id == assetId);
        if (asCopy) {
          assets.add(
            VaultAsset._fromMap({
              ...matches.single._toMap(),
              'id': VaultAsset.newId(),
              'name': matches.single.name + tr('（恢复副本）', ' (Restored copy)'),
            }),
          );
        } else if (index == -1) {
          assets.add(matches.single);
        } else {
          assets[index] = matches.single;
        }
        restored[accountId] = current.withAssets(assets);
      } else {
        if (asCopy) {
          restored[target] = VaultAccount._fromMap({
            ...account._toMap(),
            'id': target,
            'label': account.label + tr('（恢复副本）', ' (Restored copy)'),
            'assets': [
              for (final a in account.assets)
                {...a._toMap(), 'id': VaultAsset.newId()},
            ],
          });
        }
        _checkRecordType<VaultPlatform>(account.platformId);
        if (!_platforms.any((platform) => platform.id == account.platformId)) {
          ids.add(account.platformId);
        }
      }
    } else {
      ids = {...disk.records.keys, ...restored.keys};
    }
    var changed = false;
    for (final id in ids) {
      final current = disk.records[id];
      final before = current == null
          ? null
          : await _decryptItem(disk, key, id, current);
      final after = _preserveNoteLock(restored[id], before);
      if (_isInstallationSeed(after)) continue;
      if (before is _VoicePart && after == null) continue;
      if (jsonEncode(before?._toMap()) == jsonEncode(after?._toMap())) continue;
      disk.records[id] = await _encryptItem(disk, key, id, after);
      changed = true;
    }
    if (!changed) return;
    // Persist the previous encrypted contents and the restore in one commit.
    disk.restorePoint = await _encodeManifest(_disk, key);
    await _publish(disk, key, generation, localEdit: true);
  }
}
