part of 'vault.dart';

// The credential and remote checkpoint belong to this installation. They're
// not a _VaultItem and never enter a revision, snapshot or another device.
class _WorkerLink {
  _WorkerLink(this.config, this.head, this.prefix, this.lastSync);

  final WorkerConfig config;
  final int head;
  final String prefix;
  final DateTime lastSync;

  Future<String> seal(String id, SecretKey key) => _seal(
    key,
    utf8.encode(
      jsonEncode({
        'origin': config.endpoint,
        'token': config.token,
        'head': head,
        'prefix': prefix,
        'synced': lastSync.millisecondsSinceEpoch,
      }),
    ),
    '$id/worker-link-v1',
  );

  // A monotonically increasing head alone cannot detect a replaced history.
  // Sequence order is fixed by the server's append-only batch transaction.
  void verifyHistory(Iterable<String> hashes) {
    if (_hash(hashes.take(head).join()) != prefix) {
      throw const VaultException(
        '远端历史与本机上次确认的版本不一致，已停止同步。请核对服务地址及备份。',
        code: 'worker_rollback',
      );
    }
  }
}

extension _WorkerSync on VaultController {
  Future<_WorkerLink?> _readWorkerLink(_Disk disk, SecretKey key) async {
    final envelope = disk.workerEnvelope;
    if (envelope == null) return null;
    // Corrupt device preferences must neither start a network request nor
    // prevent an otherwise valid local vault from opening.
    try {
      final raw = await _open(key, envelope, '${disk.id}/worker-link-v1');
      final data = jsonDecode(utf8.decode(raw));
      if (data is! Map ||
          data['origin'] is! String ||
          data['token'] is! String ||
          data['head'] is! int ||
          data['head'] < 1 ||
          data['prefix'] is! String ||
          data['synced'] is! int) {
        return null;
      }
      return _WorkerLink(
        WorkerConfig(
          endpoint: data['origin'] as String,
          token: data['token'] as String,
          allowLoopback: _allowWorkerLoopback,
        ),
        data['head'] as int,
        data['prefix'] as String,
        DateTime.fromMillisecondsSinceEpoch(data['synced'] as int),
      );
    } on SecretBoxAuthenticationError {
      return null;
    } on FormatException {
      return null;
    } on VaultException {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  Future<T> _withWorker<T>(
    WorkerConfig config,
    int generation,
    Future<T> Function(WorkerTransport) action,
  ) async {
    if (config.allowLoopback && !_allowWorkerLoopback) {
      throw const VaultException('请使用 HTTPS 同步服务。');
    }
    _checkGeneration(generation);
    final api = WorkerTransport(config);
    _workerTransport = api;
    try {
      final result = await action(api);
      _checkGeneration(generation);
      return result;
    } finally {
      api.close();
      _workerTransport = null;
    }
  }

  Future<void> _openWorker(WorkerConfig config, {required bool replacing}) {
    final attempt = _importGeneration;
    return _queueWorker((generation) async {
      if (replacing) {
        if (!unlocked || pendingImport) {
          throw const VaultException('请先解锁本机保险箱。');
        }
      } else {
        _requireEmpty();
      }
      void current() {
        _checkGeneration(generation);
        if (_importGeneration != attempt) {
          throw const VaultException('已取消打开保险箱。', code: 'import_cancelled');
        }
      }

      current();
      final remote = await _withWorker(
        config,
        generation,
        (api) => api.read(local: const {}),
      );
      current();
      if (remote.vault == null || remote.files.isEmpty) {
        throw const VaultException('Cloudflare 中还没有保险箱，请先从已有设备开启同步。');
      }
      final graph = _FolderGraph.read(
        remote.files,
        expectedVault: remote.vault,
      );
      final incoming = _Disk(
        _Record(graph.newestHeader().payload!),
        {},
        folderNodes: remote.files,
      );
      if (incoming.id != remote.vault) throw _invalidFolder;
      if (replacing && incoming.id == _disk.id) {
        throw const VaultException('两端是同一个保险箱，请直接开启同步。', code: 'same_vault');
      }
      // Keep this staged only in memory until the password, MACs, complete
      // graph and all library references have been verified during _activate.
      _stagedWorker = _WorkerLink(
        config,
        remote.head,
        _hash(remote.files.keys.join()),
        DateTime.now(),
      );
      _stageFolderImport(incoming, replacing);
    });
  }

  Future<void> _unlockWorker(
    String password,
    WorkerConfig config,
    int generation,
  ) async {
    if (!canUnlockWithWorkerPassword) {
      throw const VaultException('本机尚未关联 Cloudflare。');
    }
    final disk = _disk.copy();
    final remote = await _withWorker(
      config,
      generation,
      (api) => api.read(local: disk.folderNodes, expectedVault: disk.id),
    );
    final graph = _FolderGraph.read(remote.files, expectedVault: disk.id);
    await _unlockRevisionHeader(
      password,
      generation,
      graph,
      disk,
      graph.newestHeader(),
      beforeActivate: (key) async {
        final linked = await _readWorkerLink(disk, key);
        if (linked == null || linked.config.endpoint != config.endpoint) {
          throw const VaultException('请输入本机原先使用的 Cloudflare 服务地址。');
        }
        linked.verifyHistory(remote.files.keys);
        // A token may have been rotated. The header alone does not yet
        // acknowledge any of the other new revisions on the server.
        disk.workerEnvelope = await _WorkerLink(
          config,
          linked.head,
          linked.prefix,
          linked.lastSync,
        ).seal(disk.id, key);
      },
    );
  }

  Future<void> _syncWorker(
    WorkerConfig config,
    int generation, {
    bool poll = false,
  }) async {
    if (!unlocked || pendingImport) throw const VaultException('请先解锁本机保险箱。');
    final prior = _worker?.config.endpoint == config.endpoint ? _worker : null;
    await _withWorker(config, generation, (api) async {
      // Poll just the head while idle. Any local store operation replaces
      // the _Disk object, forcing a full reconciliation on the next pass.
      if (poll &&
          prior != null &&
          identical(_workerSyncedDisk, _state) &&
          _workerVerifiedAt != null &&
          DateTime.now().difference(_workerVerifiedAt!).abs() <
              const Duration(minutes: 5)) {
        final remote = await api.status();
        _checkGeneration(generation);
        if (remote.head == prior.head && remote.vault == _disk.id) {
          _worker = _WorkerLink(
            config,
            prior.head,
            prior.prefix,
            DateTime.now(),
          );
          return;
        }
      }
      for (var attempt = 0; ; attempt++) {
        final disk = _disk.copy();
        final remote = await api.read(
          local: disk.folderNodes,
          expectedVault: disk.id,
          minimumHead: prior?.head ?? 0,
        );
        _checkGeneration(generation);
        prior?.verifyHistory(remote.files.keys);
        if (remote.files.isNotEmpty) {
          // Fail closed even if a missing parent happens to exist locally.
          _FolderGraph.read(
            remote.files,
            expectedVault: disk.id,
          ).newestHeader();
        }
        final additions = await _mergeRevisions(disk, remote.files, generation);
        _checkGeneration(generation);
        final int head;
        try {
          head = await api.write(
            vault: disk.id,
            base: remote.head,
            entries: additions,
          );
        } on VaultException catch (e) {
          if (e.code != 'worker_stale' || attempt >= 2) rethrow;
          _checkGeneration(generation);
          continue;
        }
        _checkGeneration(generation);
        final link = _WorkerLink(
          config,
          head,
          _hash([...remote.files.keys, ...additions.keys].join()),
          DateTime.now(),
        );
        final linked = _disk.copy();
        linked.workerEnvelope = await link.seal(linked.id, _unlockedKey);
        await _store(linked, generation: generation);
        _checkGeneration(generation);
        _worker = link;
        _workerSyncedDisk = linked;
        _workerVerifiedAt = link.lastSync;
        return;
      }
    });
  }
}
