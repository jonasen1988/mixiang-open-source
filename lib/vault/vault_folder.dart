part of 'vault.dart';

String _hash(String text) =>
    digest.sha256.convert(utf8.encode(text)).toString();

const _invalidFolder = VaultException('同步文件校验失败，未修改本机秘箱。');
final _hashPattern = RegExp(r'^[0-9a-f]{64}$');
final _recordSlotPattern = RegExp(
  r'^record-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

Future<digest.Hmac> _folderSigner(SecretKey key) async {
  final derived = digest.Hmac(
    digest.sha256,
    await key.extractBytes(),
  ).convert(utf8.encode('keyfolio-folder-authentication-v1'));
  return digest.Hmac(digest.sha256, derived.bytes);
}

// Each append-only file is named by the SHA-256 of its exact UTF-8 contents.
// Parents represent edits this writer observed, never a device clock. A join
// references a winning revision, and a conflict copy references its source.
// These references make independently constructed merges byte-identical.
class _Revision {
  _Revision(
    this.hash,
    this.raw,
    this.slot,
    this.parents,
    this.payload,
    this.source,
    this.core,
    this.tag,
  );
  final String hash, raw, slot;
  final List<String> parents;
  final String? payload, source;
  final List<dynamic> core;
  final List<int> tag;
  bool get isJoin => source != null && parents.isNotEmpty;

  static _Revision parse(String hash, String raw, {String? expectedVault}) {
    if (_hash(raw) != hash) throw _invalidFolder;
    final data = jsonDecode(raw);
    if (data is! List ||
        data.length != 7 ||
        data[0] != 1 ||
        data[1] is! String ||
        data[2] is! String ||
        data[3] is! List ||
        data[6] is! String) {
      throw _invalidFolder;
    }
    if (expectedVault != null && data[1] != expectedVault) {
      throw const VaultException(
        '同步位置包含另一个保险箱。两份保险箱均已保留。',
        code: 'foreign_vault',
      );
    }
    final slot = data[2] as String;
    if (slot != 'header' && !_recordSlotPattern.hasMatch(slot)) {
      throw _invalidFolder;
    }
    final items = data[3] as List;
    if (!items.every((id) => id is String && _hashPattern.hasMatch(id))) {
      throw _invalidFolder;
    }
    final parents = items.cast<String>();
    if (parents.toSet().length != parents.length ||
        !listEquals(parents, [...parents]..sort())) {
      throw _invalidFolder;
    }
    final payload = data[4], source = data[5];
    if (!((payload is String && source == null) ||
        (payload == null &&
            source is String &&
            _hashPattern.hasMatch(source)))) {
      throw _invalidFolder;
    }
    final tag = base64.decode(data[6] as String);
    if (tag.length != 32 || jsonEncode(data) != raw) throw _invalidFolder;
    return _Revision(
      hash,
      raw,
      slot,
      parents,
      payload as String?,
      source as String?,
      data.sublist(0, 6),
      tag,
    );
  }
}

class _FolderGraph {
  _FolderGraph.read(
    Map<String, String> entries, {
    String? expectedVault,
    this.downloading = false,
  }) : vault = expectedVault {
    for (final entry in entries.entries) {
      final node = _Revision.parse(
        entry.key,
        entry.value,
        expectedVault: vault,
      );
      vault ??= node.core[1] as String;
      nodes[node.hash] = node;
      (heads[node.slot] ??= {}).add(node.hash);
    }
    for (final node in nodes.values) {
      for (final p in node.parents) {
        if (_required(p).slot != node.slot) throw _invalidFolder;
      }
      if (node.source case final source?) {
        final original = _required(source);
        if (node.isJoin) {
          if (original.slot != node.slot || original.isJoin) {
            throw _invalidFolder;
          }
        } else if (node.slot != _copySlot(source) ||
            original.slot == 'header') {
          throw _invalidFolder;
        }
      }
      heads[node.slot]!.removeAll(node.parents);
    }
  }
  String? vault;
  final bool downloading;
  final nodes = <String, _Revision>{};
  final heads = <String, Set<String>>{};
  Map<String, String> get files =>
      nodes.map((key, node) => MapEntry(key, node.raw));
  _Revision _required(String id) =>
      nodes[id] ??
      (throw VaultException(
        '同步文件尚未全部到达，请稍后重试。',
        code: downloading ? 'folder_downloading' : null,
      ));

  void verify(digest.Hmac signer) {
    for (final node in nodes.values) {
      if (digest.Digest(node.tag) !=
          signer.convert(utf8.encode(jsonEncode(node.core)))) {
        throw _invalidFolder;
      }
    }
  }

  _Revision add(
    digest.Hmac signer,
    String slot,
    Iterable<String> parents, {
    String? payload,
    String? source,
  }) {
    final core = [1, vault!, slot, parents.toList()..sort(), payload, source];
    final tag = signer.convert(utf8.encode(jsonEncode(core)));
    final raw = jsonEncode([...core, base64.encode(tag.bytes)]);
    final id = _hash(raw);
    final existing = nodes[id];
    if (existing != null) return existing;
    final node = _Revision.parse(id, raw, expectedVault: vault);
    nodes[id] = node;
    (heads[slot] ??= {})
      ..removeAll(node.parents)
      ..add(id);
    return node;
  }

  List<_Revision> alternatives(String slot) {
    final actual = <String, _Revision>{};
    for (final id in heads[slot] ?? <String>{}) {
      final leaf = nodes[id]!;
      final version = leaf.isJoin ? nodes[leaf.source]! : leaf;
      actual[version.hash] = version;
    }
    if (actual.length > 1) {
      // Overlapping merges can refer back to a version that another leaf
      // already superseded. Exclude that older value from conflict copies.
      final ancestors = <String>{};
      final stack = [for (final node in actual.values) ...node.parents];
      while (stack.isNotEmpty) {
        final id = stack.removeLast();
        if (ancestors.add(id)) stack.addAll(nodes[id]!.parents);
      }
      actual.removeWhere((key, _) => ancestors.contains(key));
    }
    return actual.values.toList()..sort((a, b) => a.hash.compareTo(b.hash));
  }

  // Only an unambiguous common ancestor can distinguish an unchanged asset
  // from a deletion. Criss-cross merges fall back to preserving both versions.
  _Revision? commonBase(List<_Revision> versions) {
    Set<String> ancestors(_Revision leaf) {
      final seen = <String>{};
      final stack = [...leaf.parents];
      while (stack.isNotEmpty) {
        final hash = stack.removeLast();
        if (seen.add(hash)) stack.addAll(nodes[hash]!.parents);
      }
      return seen;
    }

    final common = ancestors(versions.first);
    for (final leaf in versions.skip(1)) {
      common.retainAll(ancestors(leaf));
      if (common.isEmpty) return null;
    }
    final nearest = {...common};
    for (final hash in common) {
      nearest.removeAll(nodes[hash]!.parents);
    }
    if (nearest.length != 1) return null;
    final base = nodes[nearest.single]!;
    return base.isJoin ? nodes[base.source] : base;
  }

  _Revision newestHeader() {
    final candidates = alternatives('header');
    if (candidates.isEmpty) {
      throw const VaultException('文件夹中尚无完整秘箱，请检查选择的文件夹或稍后重试。');
    }
    int revision(_Revision n) {
      final keys = jsonDecode(n.payload ?? (throw _invalidFolder));
      if (keys is! Map || keys['id'] != vault || keys['revision'] is! int) {
        throw _invalidFolder;
      }
      return keys['revision'] as int;
    }

    var winner = candidates.first;
    var latest = revision(winner);
    for (final candidate in candidates.skip(1)) {
      final version = revision(candidate);
      if (version > latest) {
        winner = candidate;
        latest = version;
      }
    }
    return winner;
  }
}

String _copySlot(String source) => 'record-${_conflictCopyId(source)}';

// Keep credentials, login links and OTP together. Each asset is a separate
// unit identified by its stable ID. Null means there is a real conflict and
// both complete versions must survive. Never rely on client time or names.
VaultAccount? _mergeAccountAssets(
  VaultAccount base,
  Iterable<VaultAccount> edits,
) {
  String details(VaultAccount account) => jsonEncode(
    account._toMap()
      ..remove('assets')
      ..remove('platform'),
  );
  final baseDetails = details(base);
  final original = {for (final a in base.assets) a.id: a};
  if (original.length != base.assets.length) return null;
  final changed = <String, VaultAsset?>{};
  VaultAccount? updated;
  for (final edit in edits) {
    if (edit.id != base.id) return null;
    if (details(edit) != baseDetails) {
      if (updated != null && details(updated) != details(edit)) return null;
      updated = edit;
    }
    final assets = {for (final a in edit.assets) a.id: a};
    if (assets.length != edit.assets.length) return null;
    // Divergent reordering needs an explicit choice too.
    if (!listEquals(
      original.keys.where(assets.containsKey).toList(),
      assets.keys.where(original.containsKey).toList(),
    )) {
      return null;
    }
    for (final id in {...original.keys, ...assets.keys}) {
      final next = assets[id];
      final data = jsonEncode(next?._toMap());
      if (data == jsonEncode(original[id]?._toMap())) continue;
      if (changed.containsKey(id) &&
          data != jsonEncode(changed[id]?._toMap())) {
        return null;
      }
      changed[id] = next;
    }
  }
  if (changed.isEmpty) return null;
  // Preserve existing order, then append new IDs deterministically on peers.
  final ids = [
    ...original.keys,
    ...(changed.keys.where((id) => !original.containsKey(id)).toList()..sort()),
  ];
  final merged = {...original, ...changed};
  return (updated ?? base).withAssets([for (final id in ids) ?merged[id]]);
}

class _FolderItems {
  _FolderItems(this.graph, this.disk, this.key);
  final _FolderGraph graph;
  final _Disk disk;
  final SecretKey key;
  final _decoded = <String, _VaultItem?>{};

  Future<_VaultItem?> item(_Revision node) async {
    if (_decoded.containsKey(node.hash)) return _decoded[node.hash];
    _VaultItem? value;
    if (node.payload case final payload?) {
      value = await _decryptItem(
        disk,
        key,
        node.slot.substring(7),
        _Record(payload),
      );
    } else {
      final original = await item(graph.nodes[node.source]!);
      if (original is! _CopyableItem || node.isJoin) throw _invalidFolder;
      value = original._conflictCopy(node.slot.substring(7));
    }
    return _decoded[node.hash] = value;
  }

  Future<String> payload(_Revision node) async {
    if (node.payload case final raw?) return raw;
    final id = node.slot.substring(7);
    final copy = await item(node);
    final before = disk.records[id];
    if (before != null) {
      final existing = await _decryptItem(disk, key, id, before);
      if (jsonEncode(existing?._toMap()) == jsonEncode(copy?._toMap())) {
        return before.payload;
      }
    }
    return (await _encryptItem(disk, key, id, copy)).payload;
  }
}

enum _FileReplica {
  selected('folderRead', 'folderWrite', 'folderStatus', '所选同步文件夹'),
  documents(
    'documentFolderRead',
    'documentFolderWrite',
    'documentFolderStatus',
    '应用 iCloud 容器',
  );

  const _FileReplica(
    this.readMethod,
    this.writeMethod,
    this.statusMethod,
    this.label,
  );
  final String readMethod, writeMethod, statusMethod, label;
}

extension _Folder on VaultController {
  Future<({bool isCloud, bool? uploaded})> _fileStatus(_FileReplica source) =>
      _run((_) async {
        final status = await _bridge.invokeMapMethod<String, dynamic>(
          source.statusMethod,
        );
        final known = _state?.documentsIdentity;
        if (source == _FileReplica.documents &&
            known != null &&
            status?['identity'] != known) {
          throw const VaultException(
            '当前 iCloud 账户已更换，请切换回原账户。',
            code: 'account_changed',
          );
        }
        return (
          isCloud: status?['isCloud'] == true,
          uploaded: status?['uploaded'] as bool?,
        );
      });

  Future<String?> _fileIdentity(_FileReplica source) async {
    if (source == _FileReplica.selected) return null;
    final known = _state?.documentsIdentity;
    if (known != null) return known;
    final status = await _bridge.invokeMapMethod<String, dynamic>(
      source.statusMethod,
    );
    final identity = status?['identity'] as String?;
    if (identity == null || identity.isEmpty) {
      throw const VaultException('无法识别应用容器的 iCloud 账户，请检查系统 iCloud 云盘设置。');
    }
    return identity;
  }

  Future<Map<String, String>> _folderFiles(
    _FileReplica source,
    String? identity,
  ) async {
    final files = await _bridge.invokeMapMethod<String, String>(
      source.readMethod,
      identity == null ? null : {'identity': identity},
    );
    if (files == null) throw VaultException('无法读取${source.label}，请稍后重试。');
    return files;
  }

  Future<void> _bootstrapFolder(
    int generation,
    _FileReplica source, {
    void Function()? beforeStage,
    bool replacing = false,
  }) async {
    if (!replacing) {
      _requireEmpty();
    } else if (!_initialized || !hasVault || pendingImport) {
      throw const VaultException('本机尚无可切换的保险箱，或正在打开其他保险箱。');
    }
    final identity = await _fileIdentity(source);
    final files = await _folderFiles(source, identity);
    if (source == _FileReplica.documents && files.isEmpty) {
      throw const VaultException(
        'iCloud 应用容器中暂时没有保险箱。',
        code: 'cloud_vault_not_found',
      );
    }
    final documents = source == _FileReplica.documents;
    final graph = _FolderGraph.read(files, downloading: documents);
    if (documents && !graph.heads.containsKey('header')) {
      throw const VaultException(
        'iCloud 正在传输秘箱的解锁信息。',
        code: 'folder_downloading',
      );
    }
    final header = graph.newestHeader();
    _checkGeneration(generation);
    beforeStage?.call();
    final incoming = _Disk(
      _Record(header.payload!),
      {},
      folderNodes: files,
      fileSources: {source.name},
      documentsIdentity: identity,
    );
    if (incoming.id != graph.vault) throw _invalidFolder;
    _stageFolderImport(incoming, replacing);
  }

  void _stageFolderImport(_Disk incoming, bool replacing) {
    if (replacing) {
      if (incoming.id == _disk.id) {
        throw const VaultException(
          '两端已经是同一个保险箱。请用原主密码解锁，然后同步。',
          code: 'same_vault',
        );
      }
      _localBeforeReplacement = _disk;
      _worker = null;
      _workerSyncedDisk = null;
      _history = const _History();
      _searchLockedNotes = false;
      _autoFillView = null;
      _generation++;
      _key?.destroy();
      _key = null;
      _items = const {};
      _notes = const [];
      _noteFolders = const [];
      _accounts = const [];
      _platforms = const [];
      _selectedBackup = null;
    }
    _stageImport(incoming);
  }

  Future<void> _unlockFolder(
    String password,
    int generation,
    _FileReplica source,
  ) async {
    if (!_linked(source)) {
      throw VaultException('此设备还未连接${source.label}。');
    }
    final disk = _disk.copy();
    final identity = await _fileIdentity(source);
    final files = await _folderFiles(source, identity);
    if (files.isEmpty) throw VaultException('${source.label}中没有秘箱解锁信息。');
    // A cached header from the other transport must not authenticate this
    // source. An incomplete replica can be retried when its history arrives.
    final graph = _FolderGraph.read(files, expectedVault: disk.id);
    final header = graph.newestHeader();
    await _unlockRevisionHeader(password, generation, graph, disk, header);
  }

  Future<void> _unlockRevisionHeader(
    String password,
    int generation,
    _FolderGraph graph,
    _Disk disk,
    _Revision header, {
    Future<void> Function(SecretKey)? beforeActivate,
  }) async {
    final localKeys = disk.keys;
    final keys = jsonDecode(header.payload!) as Map<String, dynamic>;
    if (header.payload != disk.header.payload &&
        (keys['revision'] as int) <= (localKeys['revision'] as int)) {
      throw const VaultException('文件夹中没有更新的解锁信息，请使用本机主密码或恢复密钥。');
    }
    final key = await _unwrapPassword(password, keys);
    try {
      await _verifyHeader(key, localKeys);
      graph.verify(await _folderSigner(key));
      await beforeActivate?.call(key);
      _checkGeneration(generation);
      disk.header = disk.header.edited(header.payload!);
      await _activate(disk, key, generation);
    } finally {
      if (!identical(key, _key)) key.destroy();
    }
  }

  Future<void> _applyFolder(
    _Disk disk,
    SecretKey key,
    _FolderGraph graph, {
    bool bootstrap = false,
  }) async {
    final signer = await _folderSigner(key);
    graph.verify(signer);
    final view = _FolderItems(graph, disk, key);
    final header = graph.newestHeader();
    await _verifyHeader(
      key,
      jsonDecode(header.payload!) as Map<String, dynamic>,
    );
    final headerHeads = graph.heads['header']!;
    if (headerHeads.length > 1) {
      graph.add(signer, 'header', headerHeads, source: header.hash);
    }
    if (!bootstrap && disk.header.payload != header.payload) {
      disk.header = disk.header.edited(header.payload!);
    }
    disk.folderApplied['header'] = _hash(header.payload!);
    final pending = graph.heads.keys.where((slot) => slot != 'header').toList();
    while (pending.isNotEmpty) {
      final slot = pending.removeLast();
      final versions = graph.alternatives(slot);
      if (versions.isEmpty) throw _invalidFolder;
      var winner = versions.first;
      _VaultItem? mergedWinner;
      if (versions.length > 1) {
        final edits = <VaultAccount>[];
        for (final version in versions) {
          final edit = await view.item(version);
          if (edit is! VaultAccount) break;
          edits.add(edit);
        }
        if (edits.length == versions.length &&
            edits.any((edit) => !edit._sameContent(edits.first))) {
          final base = graph.commonBase(versions);
          final original = base == null ? null : await view.item(base);
          if (original is VaultAccount) {
            mergedWinner = _mergeAccountAssets(original, edits);
          }
        }
      }
      if (versions.length > 1 && mergedWinner == null) {
        final distinct = <String, _Revision>{};
        _VaultItem? protected;
        var priority = -1;
        for (final candidate in versions) {
          final account = await view.item(candidate);
          if (_directNoteLock(account) != null) {
            protected ??= account;
          } else if (account is VaultNote && account.folderLockHash != null) {
            protected ??= account;
          }
          final identity = _mergeContent(account);
          final rank = _mergePriority(account);
          if (rank > priority) {
            winner = candidate;
            priority = rank;
          }
          distinct.putIfAbsent(identity, () => candidate);
        }
        final winning = await view.item(winner);
        if (_directNoteLock(winning) != null) protected = winning;
        final secured = _preserveNoteLock(winning, protected);
        if (!identical(secured, winning)) mergedWinner = secured;
        // Keep a deletion on the original record. Concurrent nonempty edits
        // survive under independently editable, reproducible account IDs.
        for (final losing in distinct.values.where((n) => n != winner)) {
          // A platform rename keeps its identity and all account references.
          // Independently editable accounts, notes and note folders keep copies.
          final item = await view.item(losing);
          if (item is! _CopyableItem || _mergePriority(item) == 0) continue;
          final copy = _copySlot(losing.hash);
          final count = graph.nodes.length;
          final securedCopy = _directNoteLock(item) == null
              ? _preserveNoteLock(item, protected)
              : item;
          if (!identical(securedCopy, item) && securedCopy is _CopyableItem) {
            // The source revision did not contain the new password. Publish
            // only a protected copy, using the usual reproducible record ID.
            if (graph.heads.containsKey(copy)) continue;
            final id = copy.substring(7);
            final payload = await _encryptItem(
              disk,
              key,
              id,
              securedCopy._conflictCopy(id),
            );
            graph.add(signer, copy, const [], payload: payload.payload);
          } else {
            graph.add(signer, copy, const [], source: losing.hash);
          }
          if (graph.nodes.length != count) pending.add(copy);
        }
      }
      final tips = graph.heads[slot]!;
      if (mergedWinner != null) {
        final payload = await _encryptItem(
          disk,
          key,
          slot.substring(7),
          mergedWinner,
        );
        winner = graph.add(signer, slot, tips, payload: payload.payload);
      } else if (tips.length > 1) {
        graph.add(signer, slot, tips, source: winner.hash);
      }
      final payload = await view.payload(winner);
      final id = slot.substring(7);
      final before = disk.records[id];
      if (before?.payload != payload) {
        disk.records[id] =
            before?.edited(payload, account: _items[id] is VaultAccount) ??
            _Record(payload);
      }
      disk.folderApplied[slot] = _hash(payload);
    }
    disk.folderNodes = graph.files;
  }

  Future<void> _syncFolder(int generation, _FileReplica source) async {
    if (!unlocked) throw const VaultException('请先解锁保险箱。');
    final disk = _disk.copy();
    final identity = await _fileIdentity(source);
    final remote = await _folderFiles(source, identity);
    if (identity != null) disk.documentsIdentity = identity;
    final additions = await _mergeRevisions(disk, remote, generation);
    if (additions.isNotEmpty) {
      _checkGeneration(generation);
      await _bridge.invokeMethod<void>(source.writeMethod, {
        'entries': additions,
        'identity': ?identity,
      });
    }
    if (!disk.fileSources.contains(source.name)) {
      final linked = disk.copy();
      linked.fileSources.add(source.name);
      await _store(linked, generation: generation);
    }
  }

  // Shared by the file and HTTP transports. Only fully verified graph data
  // becomes local state. The caller owns transport acknowledgement and retries.
  Future<Map<String, String>> _mergeRevisions(
    _Disk disk,
    Map<String, String> remote,
    int generation,
  ) async {
    _checkGeneration(generation);
    final key = _unlockedKey;
    final payloads = {
      'header': disk.header.payload,
      for (final entry in disk.records.entries)
        'record-${entry.key}': entry.value.payload,
    };
    final edits = payloads.entries
        .where((e) => _hash(e.value) != disk.folderApplied[e.key])
        .toList();
    if (edits.isEmpty && mapEquals(remote, disk.folderNodes)) {
      return const {};
    }
    final local = _FolderGraph.read(disk.folderNodes, expectedVault: disk.id);
    final signer = await _folderSigner(key);
    for (final edit in edits) {
      local.add(
        signer,
        edit.key,
        local.heads[edit.key] ?? const [],
        payload: edit.value,
      );
    }
    final graph = _FolderGraph.read({
      ...local.files,
      ...remote,
    }, expectedVault: disk.id);
    await _applyFolder(disk, key, graph);
    // Record any migration or concurrent restoration of a deleted parent in
    // this transfer so peers can materialize the same consistent directory.
    final merged = await _readLibrary(disk, key);
    if (merged.repaired) {
      for (final record in disk.records.entries) {
        final slot = 'record-${record.key}';
        final hash = _hash(record.value.payload);
        if (disk.folderApplied[slot] != hash) {
          graph.add(
            signer,
            slot,
            graph.heads[slot] ?? const [],
            payload: record.value.payload,
          );
          disk.folderApplied[slot] = hash;
        }
      }
      disk.folderNodes = graph.files;
    }
    final additions = Map.of(disk.folderNodes)
      ..removeWhere((id, _) => remote.containsKey(id));
    // Persist authored revisions and their observed parents before transferring
    // any file. Interrupted or partially delivered writes can then be replayed.
    await _publish(disk, key, generation, prepared: merged);
    return additions;
  }
}
