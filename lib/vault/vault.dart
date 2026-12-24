import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data' show BytesBuilder;

import 'package:crypto/crypto.dart' as digest;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:lpinyin/lpinyin.dart' as pinyin;

import '../ui/l10n.dart';
import 'password_policy.dart';

part 'vault_model.dart';
part 'vault_history.dart';
part 'vault_notes.dart';
part 'vault_note_locks.dart';
part 'vault_services.dart';
part 'vault_voice.dart';
part 'vault_crypto.dart';
part 'vault_asset_batch.dart';
part 'vault_devices.dart';
part 'vault_cloud.dart';
part 'vault_folder.dart';
part 'vault_autofill.dart';
part 'vault_windows.dart';
part 'vault_android.dart';
part 'vault_android_qiniu.dart';
part 'vault_worker_http.dart';
part 'vault_worker.dart';
part 'vault_device_unlock.dart';

class VaultController extends ChangeNotifier {
  VaultController({
    MethodChannel? channel,
    MethodChannel? autoFillChannel,
    bool allowWorkerLoopback = false,
  }) : _allowWorkerLoopback = allowWorkerLoopback,
       _bridge =
           channel ??
           (Platform.isWindows
               ? const WindowsVaultServices()
               : Platform.isAndroid
               ? const AndroidVaultServices()
               : const MethodChannel('vault/apple')),
       _autoFill =
           autoFillChannel ??
           (channel == null && (Platform.isIOS || Platform.isAndroid)
               ? const MethodChannel('vault/autofill')
               : null);

  final bool _allowWorkerLoopback;
  _WorkerLink? _worker, _stagedWorker;
  WorkerTransport? _workerTransport;
  int _workerEpoch = 0;
  DateTime? _workerVerifiedAt;
  _Disk? _workerSyncedDisk;
  final MethodChannel _bridge;
  final MethodChannel? _autoFill;
  String? _autoFillDigest;
  List<VaultAccount>? _autoFillView;
  String? _autoFillHeader;
  bool? _autoFillBiometric;
  String? autoFillError;
  late File _file;
  _Disk? _state;
  SecretKey? _key;
  Map<String, _VaultItem> _items = const {};
  List<VaultNote> _notes = const [];
  List<VaultNoteFolder> _noteFolders = const [];
  bool _searchLockedNotes = false;
  List<VaultAccount> _accounts = const [];
  List<VaultPlatform> _platforms = const [];
  final _legacyPasswordBaselines = Expando<String>();
  _History _history = const _History();
  Future<void> _queue = Future.value();
  int _generation = 0;
  int _importGeneration = 0;
  int? _observedSession;
  String? _documentStamp;
  final _unappliedDocuments = <String>{};
  Future<({int total, int ready, bool discovering, int downloading})>?
  _downloadPoll;
  bool _initialized = false;
  bool _pendingImport = false;
  QiniuBackupConfig? _recoveryQiniu;
  bool _importFromQiniu = false;
  _Disk? _localBeforeReplacement;
  ({String id, _Disk snapshot})? _selectedBackup;

  bool get initialized => _initialized;
  int get sessionGeneration => _generation;
  Directory get localDirectory => _file.parent;
  bool get hasVault => _state != null;
  bool get pendingImport => _pendingImport;
  bool get hasStagedReplacement => _localBeforeReplacement != null;
  bool get unlocked => _key != null;
  String? get navigationVaultId => unlocked ? _state?.id : null;

  // A CloudKit binding is written before publishing the first encrypted record.
  bool get hasCloudKitHistory {
    final disk = _state;
    return disk != null &&
        (disk.cloudAccount != null ||
            disk.header.version != null ||
            disk.records.values.any((record) => record.version != null));
  }

  bool get canUnlockWithCloudPassword =>
      !unlocked &&
      !pendingImport &&
      _state?.cloudAccount != null &&
      _state?.header.version != null;
  bool _linked(_FileReplica source) =>
      !unlocked &&
      !pendingImport &&
      (_state?.fileSources.contains(source.name) ?? false);
  bool get canUnlockWithFolderPassword => _linked(_FileReplica.selected);
  bool get canUnlockWithDocumentsPassword => _linked(_FileReplica.documents);
  bool get biometricEnabled => _state?.biometric ?? false;
  bool get maskPasswords => _state?.maskPasswords ?? true;
  bool get passwordlessEnabled =>
      !pendingImport && !biometricEnabled && _state?.deviceEnvelope != null;
  bool get canUnlockPasswordless =>
      passwordlessEnabled && !_disk.passwordlessPaused && !unlocked;

  Future<void> _saveDevicePreferences(
    _Disk disk,
    int generation, {
    _History? history,
  }) async {
    await _store(disk, generation: generation);
    _checkGeneration(generation);
    if (history != null) _history = history;
    notifyListeners();
  }

  Future<void> setMaskPasswords(bool value) => _run((generation) async {
    if (!unlocked) throw const VaultException('请先解锁保险箱。');
    if (maskPasswords == value) return;
    await _saveDevicePreferences(
      _disk.copy()..maskPasswords = value,
      generation,
    );
  });

  Future<void> enablePasswordless(String masterPassword) =>
      _run((generation) => _enableDeviceUnlock(masterPassword, generation));

  Future<void> disablePasswordless() => _run((generation) async {
    if (!unlocked) throw const VaultException('请先解锁保险箱。');
    if (!passwordlessEnabled) return;
    await _removeDeviceUnlock(generation);
  });

  Future<void> pausePasswordless() => _run((generation) async {
    if (!unlocked || !passwordlessEnabled) return;
    await _store(
      _disk.copy()..passwordlessPaused = true,
      generation: generation,
    );
  });

  Future<void> unlockPasswordless() => _run(_unlockDevice);
  List<VaultNote> get notes => _notes;
  List<VaultNoteFolder> get noteFolders => _noteFolders;
  bool get includeLockedNotesInSearch => unlocked && _searchLockedNotes;
  String? noteLock(String id) => _directNoteLock(_items[id]);
  bool isNoteProtected(VaultNote note) =>
      note.lockHash != null ||
      note.folderLockHash != null ||
      noteLock(note.id) != null ||
      (note.folderId != null && noteLock(note.folderId!) != null);

  Future<bool> verifyNotePassword(String id, String password) =>
      _run((generation) async {
        _requireNoteItem(id);
        final result = await _checkNotePassword(noteLock(id), password);
        _checkGeneration(generation);
        return result;
      });

  Future<void> setNotePassword(
    String id,
    String? newPassword, {
    String? currentPassword,
  }) => _run(
    (generation) =>
        _setNotePassword(id, newPassword, currentPassword, generation),
  );

  Future<void> setIncludeLockedNotesInSearch(
    bool value,
    String masterPassword,
  ) => _run((generation) => _setSearchGrant(value, masterPassword, generation));

  Future<void> clearNotePasswords(String masterPassword) =>
      _run((generation) => _clearNotePasswords(masterPassword, generation));
  List<VaultPlatform> get platforms => _platforms;
  List<VaultAccount> get accounts => _accounts;
  _Disk get _disk => _state ?? (throw const VaultException('请先创建或恢复密码库。'));
  SecretKey get _unlockedKey =>
      _key ?? (throw const VaultException('请先解锁密码库。'));

  Future<T> _run<T>(Future<T> Function(int) operation) {
    final generation = _generation;
    final task = _queue.then((_) async {
      _checkGeneration(generation);
      try {
        final result = await operation(generation);
        await _refreshAutoFill();
        return result;
      } on SecretBoxAuthenticationError {
        throw const VaultException('解密失败，请检查主密码、恢复密钥或备份文件。');
      } on FileSystemException {
        throw const VaultException('无法读写本机密码库，请检查磁盘空间和系统权限。');
      } on FormatException {
        throw const VaultException('密码库数据格式有误。');
      } on PlatformException catch (error) {
        throw VaultException(
          error.message ?? 'Apple 服务暂时不可用，请稍后重试。',
          code: error.code,
        );
      } on MissingPluginException {
        throw const VaultException('当前平台未连接所需的 Apple 服务。');
      }
    });
    _queue = task.then<void>((_) {}, onError: (Object e, StackTrace s) {});
    return task;
  }

  void _checkGeneration(int generation) {
    if (generation != _generation) throw const VaultException('密码库已锁定，请重新解锁。');
  }

  Future<void> initialize() => _run((_) async {
    if (_initialized) return;
    final path = await _bridge.invokeMethod<String>('dataDirectory');
    if (path == null) throw const VaultException('无法定位本地密码库。');
    final directory = await Directory(path).create(recursive: true);
    _file = File('${directory.path}/vault-v1.json');
    if (await _file.exists()) {
      _state = _Disk.fromMap(
        jsonDecode(await _file.readAsString()) as Map<String, dynamic>,
      );
      await _finishBiometricCleanup(_disk);
    }
    _initialized = true;
    notifyListeners();
  });

  void _stageImport(_Disk disk, {bool fromQiniu = false}) {
    _importFromQiniu = fromQiniu;
    if (!fromQiniu) _recoveryQiniu = null;
    _state = disk;
    _pendingImport = true;
    notifyListeners();
  }

  void cancelPendingImport() {
    // An incoming cloud vault or snapshot might still be waiting for bytes.
    _importGeneration++;
    _stagedWorker = null;
    if (!unlocked) cancelWorkerRequest();
    _recoveryQiniu = null;
    _importFromQiniu = false;
    if (!_pendingImport) return;
    _generation++;
    _state = _localBeforeReplacement;
    _localBeforeReplacement = null;
    _selectedBackup = null;
    _pendingImport = false;
    notifyListeners();
  }

  Future<void> _store(_Disk disk, {int? generation}) async {
    final temp = File('${_file.path}.tmp');
    await temp.writeAsString(jsonEncode(disk.toMap()), flush: true);
    if (_autoFill != null && _invalidatesAutoFill(disk)) {
      await _clearAutoFill();
    }
    if (generation != null && generation != _generation) {
      await temp.delete();
      _checkGeneration(generation);
    }
    temp.renameSync(_file.path);
    _state = disk;
  }

  File _biometricCleanupMarker(_Disk disk) => File(
    '${_file.parent.path}/replaced-vaults/.clear-device-key-${_hash(disk.id)}',
  );

  Future<void> _finishBiometricCleanup(_Disk disk) async {
    // A locked Keychain can temporarily reject deletion. The new file already
    // disables biometric unlock. Retry on launch, and never delete a credential
    // that has subsequently been enrolled for this vault.
    final marker = _biometricCleanupMarker(disk);
    try {
      if (!await marker.exists()) return;
      if (!disk.biometric) await _bridge.invokeMethod<void>('biometricClear');
      if (disk.deviceEnvelope == null && await marker.length() > 0) {
        await _bridge.invokeMethod<void>('passwordlessClear');
      }
      await marker.delete();
    } on PlatformException {
      return;
    } on MissingPluginException {
      return;
    } on FileSystemException {
      return;
    }
  }

  // Preserve the exact previous file in private Application Support. Only the
  // final synchronous rename commits the swap, so a lock or cancellation during
  // any of the asynchronous reads/writes leaves the original active on disk.
  Future<void> _commitReplacement(
    _Disk next,
    _Disk original,
    int generation,
  ) async {
    final bytes = await _file.readAsBytes();
    final stored = _Disk.fromMap(
      jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
    );
    if (stored.id != original.id) {
      throw const VaultException('本机保险箱在切换期间已更改，请重新打开后再试。');
    }
    final archiveDir = await Directory(
      '${_file.parent.path}/replaced-vaults',
    ).create();
    final hash = digest.sha256.convert(bytes).toString();
    final file = File('${archiveDir.path}/vault-$hash.json');
    final work = await archiveDir.createTemp('.switch-');
    try {
      if (await file.exists()) {
        if (!listEquals(bytes, await file.readAsBytes())) {
          throw const VaultException('本机旧保险箱副本校验失败，已保留原保险箱。');
        }
      } else {
        final backup = File('${work.path}/original');
        await backup.writeAsBytes(bytes, flush: true);
        if (!listEquals(bytes, await backup.readAsBytes())) {
          throw const VaultException('未能完整保留本机旧保险箱。');
        }
        await backup.rename(file.path);
      }
      final staged = File('${work.path}/next');
      await staged.writeAsString(jsonEncode(next.toMap()), flush: true);
      await _biometricCleanupMarker(next).writeAsString(
        original.deviceEnvelope == null ? '' : 'device',
        flush: true,
      );
      if (!listEquals(bytes, await _file.readAsBytes())) {
        throw const VaultException('本机保险箱在切换期间已更改，请重新打开后再试。');
      }
      _checkGeneration(generation);
      if (_autoFill != null) await _clearAutoFill();
      _checkGeneration(generation);
      staged.renameSync(_file.path);
      _state = next;
      _pendingImport = false;
      _localBeforeReplacement = null;
    } finally {
      // A failed scratch cleanup must not turn a successful commit into a
      // reported failure. The private scratch directory holds ciphertext only.
      try {
        work.deleteSync(recursive: true);
      } on FileSystemException {
        // The active vault is already committed. An unused staging directory is safe to retain.
      }
    }
  }

  Future<void> _publish(
    _Disk disk,
    SecretKey key,
    int generation, {
    _Library? prepared,
    bool localEdit = false,
    VaultHistoryItem? restored,
  }) async {
    final clear = prepared ?? await _readLibrary(disk, key);
    _checkGeneration(generation);
    final history = await _captureChanges(
      disk,
      key,
      clear,
      localEdit,
      restored,
    );
    _checkGeneration(generation);
    await _store(disk, generation: generation);
    _checkGeneration(generation);
    _history = history;
    _setLibrary(clear);
    notifyListeners();
  }

  void _setLibrary(_Library library) {
    _items = library.items;
    _searchLockedNotes = library.searchLockedNotes;
    _notes = List.unmodifiable(library.items.values.whereType<VaultNote>());
    _noteFolders = List.unmodifiable(
      library.items.values.whereType<VaultNoteFolder>(),
    );
    _accounts = List.unmodifiable(library.accounts);
    _platforms = library.sortedPlatforms;
    for (final account in _accounts) {
      if (!isPrintablePassword(account.password)) {
        _legacyPasswordBaselines[account] = _disk.id;
      }
    }
  }

  void _requireEmpty() {
    if (!_initialized) throw const VaultException('本地密码库尚未就绪。');
    if (hasVault) throw const VaultException('本机已有密码库。');
  }

  void _validatePassword(String password) {
    if (!isPrintablePassword(password)) {
      throw const VaultException('主密码只支持可打印的半角英文字母、数字、空格和符号。');
    }
    if (password.isEmpty) {
      throw const VaultException('请输入主密码。');
    }
  }

  Future<SecretKey> _derive(String password, Map keys) async {
    if (keys['rounds'] != _rounds) {
      throw const VaultException('不支持此密码库的密钥派生参数。');
    }
    final salt = keys['salt'] as String;
    if (base64.decode(salt).length != 16) {
      throw const VaultException('密码库密钥参数有误。');
    }
    final raw = await _bridge.invokeMethod<String>('derivePasswordKey', {
      'password': password,
      'salt': salt,
      'iterations': _rounds,
    });
    if (raw == null || base64.decode(raw).length != 32) {
      throw const VaultException('无法生成密码密钥。');
    }
    return _secret(base64.decode(raw));
  }

  Future<void> _wrapPassword(
    Map<String, dynamic> keys,
    SecretKey key,
    String password,
  ) async {
    keys['revision'] = (keys['revision'] as int? ?? 0) + 1;
    keys['salt'] = base64.encode(_randomBytes(16));
    keys['rounds'] = _rounds;
    final wrapping = await _derive(password, keys);
    try {
      keys['pass'] = await _seal(
        wrapping,
        await key.extractBytes(),
        "${keys['id']}/master",
      );
    } finally {
      wrapping.destroy();
    }
    keys['auth'] = await _seal(
      key,
      _printableMasterPolicy,
      _headerContext(keys),
    );
  }

  // Import exactly the key material used by the existing recovery envelope.
  // Only an absent input requests generation. Never replace a bad input silently.
  Uint8List _setupRecoveryBytes(String? code, String password) {
    if (code == null) return _randomBytes(32);
    final text = code.trim();
    const invalid = VaultException('请输入完整的 43 位 Base64URL 恢复密钥。');
    if (!RegExp(r'^[A-Za-z0-9_-]{43}=?$').hasMatch(text)) throw invalid;
    final Uint8List bytes;
    try {
      bytes = base64Url.decode(base64Url.normalize(text));
    } on FormatException {
      throw invalid;
    }
    final canonical = base64Url.encode(bytes).replaceAll('=', '');
    if (bytes.length != 32 || canonical != text.substring(0, 43)) {
      bytes.fillRange(0, bytes.length, 0);
      throw invalid;
    }
    if (bytes.every((b) => b == bytes.first) ||
        password == canonical ||
        password == '$canonical=') {
      bytes.fillRange(0, bytes.length, 0);
      throw const VaultException('请使用独立生成的随机恢复密钥，不能使用重复字节或主密码。');
    }
    return bytes;
  }

  Future<String> setup(String password, {String? recoveryCode}) =>
      _run((generation) async {
        _requireEmpty();
        _validatePassword(password);
        final recovery = _setupRecoveryBytes(recoveryCode, password);
        final key = _secret(_randomBytes(32));
        final recoveryKey = _secret(recovery);
        final id = VaultAccount.newId();
        final keys = <String, dynamic>{'id': id, 'format': 1};
        try {
          keys['recovery'] = await _seal(
            recoveryKey,
            await key.extractBytes(),
            '$id/recovery',
          );
          await _wrapPassword(keys, key, password);
          _checkGeneration(generation);
          await _store(_Disk(_Record(jsonEncode(keys)), {}));
          _checkGeneration(generation);
          _key = key;
          _recoveryQiniu = null;
          notifyListeners();
          return base64Url.encode(recovery).replaceAll('=', '');
        } finally {
          recoveryKey.destroy();
          recovery.fillRange(0, recovery.length, 0);
          if (!identical(_key, key)) key.destroy();
        }
      });

  Future<SecretKey> _unwrapPassword(
    String password,
    Map<String, dynamic> keys,
  ) async {
    final wrapping = await _derive(password, keys);
    try {
      return _secret(
        await _open(wrapping, keys['pass'] as String, "${keys['id']}/master"),
      );
    } finally {
      wrapping.destroy();
    }
  }

  Future<void> unlock(String password) => _run((generation) async {
    final disk = _disk.copy();
    await _activate(
      disk,
      await _unwrapPassword(password, disk.keys),
      generation,
    );
  });

  Future<void> unlockWithCloudPassword(String password) =>
      _run((generation) => _unlockFromHeader(password, generation));

  Future<void> _activate(_Disk disk, SecretKey key, int generation) async {
    try {
      await _verifyHeader(key, disk.keys);
      final importing = _pendingImport;
      final persist =
          importing ||
          disk.passwordlessPaused ||
          disk.pendingSnapshot != null ||
          disk.header != _disk.header;
      disk.passwordlessPaused = false;
      if (disk.pendingSnapshot != null) {
        disk.records.addAll(
          await _snapshotRecords(disk, key, disk.pendingSnapshot!),
        );
        disk.pendingSnapshot = null;
      }
      if (importing && disk.folderNodes.isNotEmpty) {
        final graph = _FolderGraph.read(
          disk.folderNodes,
          expectedVault: disk.id,
        );
        await _applyFolder(disk, key, graph, bootstrap: true);
      }
      late final _Library clear;
      try {
        clear = await _readLibrary(disk, key);
      } on VaultException catch (error) {
        // The first inventory can contain a child revision before iCloud
        // exposes its parent folder/platform. Only authenticated entries can
        // reach this retry; keep a pending import read-only until complete.
        if (error.code != 'folder_downloading' ||
            !importing ||
            !disk.fileSources.contains(_FileReplica.documents.name)) {
          rethrow;
        }
        _checkGeneration(generation);
        final latest = await _folderFiles(
          _FileReplica.documents,
          disk.documentsIdentity,
        );
        final graph = _FolderGraph.read(
          {...disk.folderNodes, ...latest},
          expectedVault: disk.id,
          downloading: true,
        );
        await _applyFolder(disk, key, graph, bootstrap: true);
        clear = await _readLibrary(disk, key);
      }
      _checkGeneration(generation);
      final recoveryQiniu = _recoveryQiniu;
      if (importing && _importFromQiniu && recoveryQiniu != null) {
        final service = _QiniuRecord.primary(disk, recoveryQiniu);
        final previous = clear.items[service.id];
        if (previous != null && previous is! _QiniuRecord) {
          throw const VaultException('备份中有重复的服务配置标识。');
        }
        if (_mergeContent(previous) != _mergeContent(service)) {
          disk.records[service.id] = await _encryptItem(
            disk,
            key,
            service.id,
            service,
          );
          clear.items[service.id] = service;
        }
      }
      final history = await _History.load(disk, key);
      _checkGeneration(generation);
      final link = importing ? _stagedWorker : await _readWorkerLink(disk, key);
      if (link != null && importing) {
        disk.workerEnvelope = await link.seal(disk.id, key);
      }
      _checkGeneration(generation);
      final original = _localBeforeReplacement;
      if (original != null) {
        await _commitReplacement(disk, original, generation);
      } else if (persist ||
          clear.repaired ||
          disk.recoveryArchive != _disk.recoveryArchive) {
        await _store(disk, generation: generation);
        _pendingImport = false;
      }
      _checkGeneration(generation);
      _key?.destroy();
      _key = key;
      _worker = link;
      _workerSyncedDisk = null;
      _stagedWorker = null;
      _recoveryQiniu = null;
      _importFromQiniu = false;
      _history = history;
      _setLibrary(clear);
      notifyListeners();
      if (original != null) {
        // The new disk keeps biometric unlock disabled. Delete the previous
        // key only after the replacement is durably committed.
        await _finishBiometricCleanup(disk);
      }
    } finally {
      if (!identical(_key, key)) key.destroy();
    }
  }

  Future<void> changeMasterPassword(
    String currentPassword,
    String newPassword,
  ) => _run((generation) async {
    if (!unlocked) throw const VaultException('请先解锁保险箱。');
    _validatePassword(newPassword);
    final disk = _disk.copy();
    final keys = disk.keys;
    final verified = await _verifiedMasterKey(currentPassword, generation);
    try {
      if (currentPassword == newPassword) return;
      await _wrapPassword(keys, verified, newPassword);
      _checkGeneration(generation);
      disk.header = disk.header.edited(jsonEncode(keys));
      await _store(disk, generation: generation);
      notifyListeners();
    } finally {
      verified.destroy();
    }
  });

  Future<void> recover(String recoveryCode, String newPassword) =>
      _run((generation) async {
        if (hasStagedReplacement) {
          throw const VaultException('切换保险箱时，请输入云端保险箱的主密码验证。');
        }
        _validatePassword(newPassword);
        final disk = _disk.copy();
        final keys = disk.keys;
        late final List<int> bytes;
        try {
          bytes = base64Url.decode(base64Url.normalize(recoveryCode.trim()));
          if (bytes.length != 32) throw const FormatException();
        } on FormatException {
          throw const VaultException('恢复密钥格式有误，请粘贴创建密码库时保存的完整密钥。');
        }
        final wrapping = _secret(bytes);
        late final SecretKey key;
        try {
          key = _secret(
            await _open(
              wrapping,
              keys['recovery'] as String,
              '${disk.id}/recovery',
            ),
          );
        } finally {
          wrapping.destroy();
          bytes.fillRange(0, bytes.length, 0);
        }
        try {
          await _verifyHeader(key, keys);
          await _wrapPassword(keys, key, newPassword);
          disk.header = disk.header.edited(jsonEncode(keys));
          await _activate(disk, key, generation);
        } finally {
          if (!identical(_key, key)) key.destroy();
        }
      });

  void lock() {
    _generation++;
    cancelWorkerRequest();
    _workerSyncedDisk = null;
    _worker = null;
    if (_stagedWorker != null) cancelPendingImport();
    _recoveryQiniu = null;
    _selectedBackup = null;
    _key?.destroy();
    _key = null;
    _items = const {};
    _history = const _History();
    _notes = const [];
    _noteFolders = const [];
    _searchLockedNotes = false;
    _accounts = const [];
    _autoFillView = null;
    _platforms = const [];
    notifyListeners();
  }

  Future<void> unlockBiometric() => _run((generation) async {
    if (!biometricEnabled) throw const VaultException('此设备尚未启用生物识别解锁。');
    final result = await _bridge.invokeMethod<String>('biometricRead');
    if (result == null) throw const VaultException('未找到设备密钥，请使用主密码。');
    await _activate(_disk.copy(), _secret(base64.decode(result)), generation);
  });

  Future<void> setBiometricEnabled(bool enabled) => _run((generation) async {
    if (enabled && passwordlessEnabled) {
      throw const VaultException('请先关闭免密解锁。');
    }
    final key = _unlockedKey;
    final disk = _disk.copy();
    if (enabled) {
      if (await _bridge.invokeMethod<bool>('biometricAvailable') != true) {
        throw const VaultException('请先在系统设置中配置可用的生物识别方式。');
      }
      _checkGeneration(generation);
      await _bridge.invokeMethod<void>('biometricSave', {
        'secret': base64.encode(await key.extractBytes()),
      });
    } else {
      await _bridge.invokeMethod<void>('biometricClear');
    }
    disk.biometric = enabled;
    await _store(disk, generation: generation);
    if (enabled) await _finishBiometricCleanup(disk);
    notifyListeners();
  });

  void _checkRecordType<T extends _VaultItem>(String id) {
    final existing = _items[id];
    if (!_recordSlotPattern.hasMatch('record-$id') ||
        (existing != null && existing is! T)) {
      throw const VaultException('记录标识无效，或已被其他类型的记录使用。');
    }
  }

  Future<void> saveNoteFolder(VaultNoteFolder folder) => _run((
    generation,
  ) async {
    final key = _unlockedKey;
    _checkRecordType<VaultNoteFolder>(folder.id);
    final name = folder.name.trim();
    if (name.isEmpty) {
      throw const VaultException('请输入文件夹名称。');
    }
    if (_noteFolders.any(
      (f) => f.id != folder.id && f.name.toLowerCase() == name.toLowerCase(),
    )) {
      throw const VaultException('同名备忘录文件夹已存在。');
    }
    final current = _items[folder.id] as VaultNoteFolder?;
    if (current?.name == name) return;
    final disk = _disk.copy();
    if (current == null && disk.records.containsKey(folder.id)) {
      throw const VaultException('此文件夹已删除。');
    }
    disk.records[folder.id] = await _encryptItem(
      disk,
      key,
      folder.id,
      VaultNoteFolder(id: folder.id, name: name, lockHash: current?.lockHash),
    );
    await _publish(disk, key, generation);
  });

  Future<void> deleteNoteFolder(String id) => _run((generation) async {
    final key = _unlockedKey;
    if (_items[id] is! VaultNoteFolder) return;
    final disk = _disk.copy();
    disk.records[id] = await _encryptItem(disk, key, id, null);
    // _readLibrary reconciles all live and trashed children in this commit.
    await _publish(disk, key, generation);
  });

  Future<VaultNote> saveNote(VaultNote note, {VaultNote? baseline}) => _run((
    generation,
  ) async {
    final key = _unlockedKey;
    _checkRecordType<VaultNote>(note.id);
    if (baseline != null && baseline.id != note.id) {
      throw const VaultException('编辑的备忘录标识不一致。');
    }
    _validateClips(note);
    final current = _items[note.id] as VaultNote?;
    // An ordinary editor, including one using a draft opened before a password
    // change, must never replace or accidentally drop a lock.
    note = _retainNoteProtection(note, current ?? baseline, _items);
    final content = _mergeContent(note);
    if (content == _mergeContent(current)) return current!;
    if (baseline != null && content == _mergeContent(baseline)) {
      if (current == null) {
        throw const VaultException('此备忘录已彻底删除。');
      }
      return current;
    }
    final stale =
        baseline != null && _mergeContent(baseline) != _mergeContent(current);
    final disk = _disk.copy();
    if (!stale && current == null && disk.records.containsKey(note.id)) {
      throw const VaultException('此备忘录已彻底删除。');
    }
    if (!stale && current?.deletedAt != null) {
      throw const VaultException('请先从最近删除中恢复此备忘录。');
    }
    final ids = <String>{};
    if (note.checklist.any((line) => line.id.isEmpty || !ids.add(line.id))) {
      throw const VaultException('每个清单项目必须有独立的标识。');
    }
    var saved = note.copyWith(
      createdAt: baseline?.createdAt ?? current?.createdAt,
    );
    final folderId = saved.folderId;
    if (folderId != null && _items[folderId] is! VaultNoteFolder) {
      if (_items.containsKey(folderId) || !disk.records.containsKey(folderId)) {
        throw const VaultException('备忘录文件夹不存在。');
      }
      saved = saved.copyWith(clearFolder: true);
    }
    if (stale) {
      // Scope idempotent retries to this particular note and edit. The keyed
      // digest keeps plaintext unguessable from the opaque public record ID.
      final digestKey = digest.Hmac(digest.sha256, await key.extractBytes());
      final edit = digestKey.convert(
        utf8.encode(
          jsonEncode([
            'keyfolio-note-editor-copy-v1',
            note.id,
            _mergeContent(baseline),
            _mergeContent(saved),
          ]),
        ),
      );
      for (var index = 0; ; index++) {
        final id = _conflictCopyId('$edit/$index');
        final candidate = saved._conflictCopy(id);
        if (!disk.records.containsKey(id)) {
          saved = candidate;
          break;
        }
        final existing = _items[id];
        if (existing is VaultNote &&
            _mergeContent(existing) == _mergeContent(candidate)) {
          return existing;
        }
      }
    }
    await _storeVoiceParts(saved, disk, key, _items);
    disk.records[saved.id] = await _encryptItem(disk, key, saved.id, saved);
    await _publish(disk, key, generation);
    return _items[saved.id] as VaultNote;
  });

  Future<void> deleteNote(String id) => _setNoteTrashed(id, true);
  Future<void> restoreNote(String id) => _setNoteTrashed(id, false);

  Future<void> _setNoteTrashed(String id, bool trash) =>
      _run((generation) async {
        final key = _unlockedKey;
        final note = _items[id];
        if (note is! VaultNote || (note.deletedAt != null) == trash) return;
        final now = DateTime.now().toUtc();
        final changed = note.copyWith(
          updatedAt: now,
          deletedAt: now,
          clearDeletedAt: !trash,
        );
        final disk = _disk.copy();
        disk.records[id] = await _encryptItem(disk, key, id, changed);
        await _publish(disk, key, generation);
      });

  Future<void> purgeNote(String id) => _run((generation) async {
    final key = _unlockedKey;
    final note = _items[id];
    if (note is! VaultNote) return;
    if (note.deletedAt == null) {
      throw const VaultException('请先将备忘录移入最近删除。');
    }
    final disk = _disk.copy();
    disk.records[id] = await _encryptItem(disk, key, id, null);
    await _publish(disk, key, generation);
  });

  Future<void> savePlatform(VaultPlatform platform) => _run((generation) async {
    final key = _unlockedKey;
    final name = platform.name.trim();
    if (name.isEmpty || !_recordSlotPattern.hasMatch('record-${platform.id}')) {
      throw const VaultException('请填写有效的平台名称及标识。');
    }
    _checkRecordType<VaultPlatform>(platform.id);
    if (_platforms.any(
      (p) => p.id != platform.id && p.name.toLowerCase() == name.toLowerCase(),
    )) {
      throw const VaultException('同名平台已存在。');
    }
    final disk = _disk.copy();
    disk.records[platform.id] = await _encryptItem(
      disk,
      key,
      platform.id,
      VaultPlatform(id: platform.id, name: name),
    );
    await _publish(disk, key, generation);
  });

  Future<void> deletePlatform(String id) => _run((generation) async {
    final key = _unlockedKey;
    if (_accounts.any((a) => a.platformId == id)) {
      throw const VaultException('请先移走或删除平台中的账户。');
    }
    if (!_platforms.any((p) => p.id == id)) return;
    final disk = _disk.copy();
    disk.records[id] = await _encryptItem(disk, key, id, null);
    await _publish(disk, key, generation, localEdit: true);
  });

  Future<String> sealEditorDraft(VaultEditorDraft draft) => _run((
    generation,
  ) async {
    final key = _unlockedKey;
    final id = _disk.id;
    final baseline = draft.baseline;
    if (baseline != null && draft.account.id != baseline.id) {
      throw const VaultException('草稿与原账户的标识不一致。');
    }
    final clear = utf8.encode(
      jsonEncode({
        'account': draft.account._toMap(),
        'baseline': baseline?._toMap(),
        'form': draft.form,
        'legacy': baseline != null && _legacyPasswordBaselines[baseline] == id,
      }),
    );
    try {
      final sealed = await _seal(key, clear, '$id/editor-draft-v1');
      _checkGeneration(generation);
      return sealed;
    } finally {
      clear.fillRange(0, clear.length, 0);
    }
  });

  Future<File> _navigationFile(String vaultId) async {
    final directory = await _bridge.invokeMethod<String>('navigationDirectory');
    if (directory == null || directory.isEmpty) {
      throw const VaultException('无法定位本机的页面恢复文件。');
    }
    final filename = 'navigation-v1-${_hash(vaultId)}.sealed';
    return File('$directory/$filename');
  }

  Future<void> persistNavigation(Map<String, dynamic> state) =>
      _run((generation) async {
        if (!_initialized || _state == null) return;
        final key = _unlockedKey;
        final id = _disk.id;
        final target = await _navigationFile(id);
        _checkGeneration(generation);
        final clear = utf8.encode(jsonEncode(state));
        final String sealed;
        try {
          sealed = await _seal(key, clear, '$id/device-navigation-v1');
        } finally {
          clear.fillRange(0, clear.length, 0);
        }
        _checkGeneration(generation);
        final temporary = File('${target.path}.${_newUuid()}.tmp');
        try {
          await temporary.writeAsString(sealed, flush: true);
          _checkGeneration(generation);
          await temporary.rename(target.path);
        } finally {
          if (await temporary.exists()) await temporary.delete();
        }
      });

  Future<Map<String, dynamic>?> consumeNavigation() => _run((generation) async {
    if (!_initialized || _state == null) return null;
    final key = _unlockedKey;
    final id = _disk.id;
    final target = await _navigationFile(id);
    if (!await target.exists()) return null;
    final sealed = await target.readAsString();
    _checkGeneration(generation);
    final clear = await _open(key, sealed, '$id/device-navigation-v1');
    try {
      final state = jsonDecode(utf8.decode(clear));
      if (state is! Map<String, dynamic>) {
        throw const VaultException('无法恢复此页面状态。');
      }
      _checkGeneration(generation);
      target.deleteSync();
      return state;
    } finally {
      clear.fillRange(0, clear.length, 0);
    }
  });

  Future<VaultEditorDraft> openEditorDraft(String sealed) => _run((
    generation,
  ) async {
    final key = _unlockedKey;
    final id = _disk.id;
    final bytes = await _open(key, sealed, '$id/editor-draft-v1');
    try {
      _checkGeneration(generation);
      final row = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final account = VaultAccount._fromMap(
        row['account'] as Map<String, dynamic>,
      );
      final source = row['baseline'] as Map<String, dynamic>?;
      final baseline = source == null ? null : VaultAccount._fromMap(source);
      if (baseline != null && baseline.id != account.id) {
        throw const VaultException('编辑草稿无效。');
      }
      if (baseline != null && row['legacy'] == true) {
        _legacyPasswordBaselines[baseline] = id;
      }
      return (
        account: account,
        baseline: baseline,
        form: row['form'] as Map<String, dynamic>,
      );
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  });

  void _checkLoginAccount(VaultAccount account, VaultAccount? previous) {
    final moved = account.platformId != previous?.platformId;
    if (moved &&
        _accounts.any(
          (a) =>
              a.id != account.id &&
              a.loginAccountId == account.id &&
              a.platformId == account.platformId,
        )) {
      throw const VaultException(
        '该平台下有账户使用此账户登录，请先解除登录关联。',
        code: 'login_account_in_use',
      );
    }
    final id = account.loginAccountId;
    if (id == null) return;
    // Sync may deliver a deletion before its dependent edits. Keep the link
    // when editing unrelated fields so the user can repair it later.
    if (!moved && id == previous?.loginAccountId) return;
    if (id == account.id) throw const VaultException('不能使用当前账户登录自身。');
    final target = _items[id];
    if (target is! VaultAccount) {
      if (id == previous?.loginAccountId) return;
      throw const VaultException('找不到关联的登录账户，请重新选择或解除关联。');
    }
    if (target.platformId == account.platformId) {
      throw const VaultException(
        '请选择其他平台的账户用于登录。',
        code: 'login_account_in_use',
      );
    }
    final candidates = loginAccountCandidates(
      accountId: account.id,
      platformId: account.platformId,
      accounts: _accounts,
    );
    if (!candidates.any((a) => a.id == id)) {
      throw const VaultException('登录账户不能循环关联，请选择其他账户。');
    }
  }

  Future<void> saveAccount(
    VaultAccount account, {
    VaultAccount? baseline,
    void Function(VaultAccount copy)? onConflictCopy,
  }) => _run((generation) async {
    final key = _unlockedKey;
    if (baseline != null && baseline.id != account.id) {
      throw const VaultException('编辑的账户标识不一致。');
    }
    _checkRecordType<VaultAccount>(account.id);
    final current = _accounts.where((a) => a.id == account.id).firstOrNull;
    if (!isPrintablePassword(account.password) &&
        account.password != current?.password &&
        !(baseline != null &&
            _legacyPasswordBaselines[baseline] == _disk.id &&
            account.password == baseline.password)) {
      throw const VaultException('账户密码只支持可打印的半角英文字母、数字、空格和符号。');
    }
    if (account._sameContent(current) ||
        (baseline != null && account._sameContent(baseline))) {
      return;
    }
    final stale = baseline != null && !baseline._sameContent(current);
    final disk = _disk.copy();
    var platform = _platforms
        .where((p) => p.id == account.platformId)
        .firstOrNull;
    if (platform == null &&
        stale &&
        account.platformId == baseline.platformId &&
        disk.records.containsKey(baseline.platformId)) {
      // The original account and its formerly empty parent may have been
      // deleted together by a peer while the user kept editing this form.
      platform = VaultPlatform(
        id: baseline.platformId,
        name: baseline.platform,
      );
      disk.records[platform.id] = await _encryptItem(
        disk,
        key,
        platform.id,
        platform,
      );
    }
    if (platform == null) throw const VaultException('请先创建并选择所属平台。');
    if (!_recordSlotPattern.hasMatch('record-${account.id}') ||
        _platforms.any((p) => p.id == account.id)) {
      throw const VaultException('账户标识无效。');
    }
    final assetIds = <String>{};
    for (final asset in account.assets) {
      if (asset.name.trim().isEmpty ||
          asset.id.isEmpty ||
          !assetIds.add(asset.id)) {
        throw const VaultException('请填写资产名称，每项资产必须使用独立标识。');
      }
    }
    var saved = account._withPlatform(platform);
    if (stale) {
      // A retry after a completed save should reuse the identical copy.
      for (final existing in _accounts.where(
        (a) => a.id != account.id && a.label == '${account.label}（冲突副本）',
      )) {
        if (saved._conflictCopy(existing.id)._sameContent(existing)) {
          onConflictCopy?.call(existing);
          return;
        }
      }
      saved = saved._conflictCopy(VaultAccount.newId());
    }
    _checkLoginAccount(saved, stale ? baseline : current);
    disk.records[saved.id] = await _encryptItem(disk, key, saved.id, saved);
    await _publish(disk, key, generation, localEdit: true);
    if (stale) onConflictCopy?.call(saved);
  });

  Future<void> deleteAccount(String id) => _run((generation) async {
    final key = _unlockedKey;
    if (!_accounts.any((a) => a.id == id)) return;
    if (_accounts.any((a) => a.id != id && a.loginAccountId == id)) {
      throw const VaultException(
        '其他账户正在使用此账户登录，请先解除登录关联再删除。',
        code: 'login_account_in_use',
      );
    }
    final disk = _disk.copy();
    disk.records[id] = await _encryptItem(disk, key, id, null);
    await _publish(disk, key, generation, localEdit: true);
  });

  Future<({bool cloudKit, bool documents})> cloudCapabilities() =>
      _run((_) async {
        final status = await _bridge.invokeMapMethod<String, dynamic>(
          'cloudCapabilities',
        );
        return (
          cloudKit: status?['cloudKit'] == true,
          documents: status?['documents'] == true,
        );
      });

  Future<({bool isCloud, bool? uploaded})> folderStatus() =>
      _fileStatus(_FileReplica.selected);
  Future<({bool isCloud, bool? uploaded})> documentsStatus() =>
      _fileStatus(_FileReplica.documents);

  /// Only unseen immutable revision IDs require another read. Upload status
  /// notifications about our own revisions never schedule a second write.
  Future<bool> hasIncomingDocuments() async {
    if (!unlocked) return false;
    final session = _generation;
    if (_observedSession != session) {
      _observedSession = session;
      _documentStamp = null;
      _unappliedDocuments.clear();
    }
    try {
      final change = await _bridge.invokeMapMethod<String, dynamic>(
        'documentChanges',
        {'previous': ?_documentStamp, 'identity': ?_disk.documentsIdentity},
      );
      if (session != _generation || !unlocked || change == null) return false;
      final names = change['keys'];
      if (names is List) {
        _unappliedDocuments
          ..clear()
          ..addAll(names.whereType<String>().where(_hashPattern.hasMatch));
      }
      _documentStamp = change['stamp'] as String?;
      _unappliedDocuments.removeWhere(_disk.folderNodes.containsKey);
      return _unappliedDocuments.isNotEmpty;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e) {
      throw VaultException(e.message ?? '暂时无法检查 iCloud 更新。', code: e.code);
    }
  }

  // Metadata must remain available while an actual file read occupies the
  // serialized vault queue. Multiple pollers can share one native lookup.
  Future<({int total, int ready, bool discovering, int downloading})>
  documentsDownloadStatus() => _downloadPoll ??= _readDownloadProgress()
      .whenComplete(() => _downloadPoll = null);

  Future<({int total, int ready, bool discovering, int downloading})>
  _readDownloadProgress() async {
    const unknown = (total: 0, ready: 0, discovering: true, downloading: 0);
    try {
      final raw = await _bridge.invokeMapMethod<String, dynamic>(
        'documentDownloadStatus',
      );
      if (raw == null) return unknown;
      int count(String field) => switch (raw[field]) {
        int n when n > 0 => n,
        _ => 0,
      };
      final total = count('total');
      final ready = count('ready').clamp(0, total);
      return (
        total: total,
        ready: ready,
        discovering: raw['discovering'] as bool? ?? true,
        downloading: count('downloading').clamp(0, total - ready),
      );
    } on MissingPluginException {
      return unknown;
    } on PlatformException catch (e) {
      throw VaultException(e.message ?? '无法读取 iCloud 下载进度。', code: e.code);
    }
  }

  Future<bool> selectSyncFolder() => _run((generation) async {
    final selected = await _bridge.invokeMethod<bool>('folderSelect') == true;
    _checkGeneration(generation);
    return selected;
  });
  bool get workerEnabled => _state?.workerEnvelope != null;
  bool get pendingWorkerImport => pendingImport && _stagedWorker != null;
  bool get canUnlockWithWorkerPassword =>
      !unlocked && !pendingImport && workerEnabled;
  String? get workerEndpoint => unlocked ? _worker?.config.endpoint : null;
  DateTime? get workerLastSync => unlocked ? _worker?.lastSync : null;

  // Cancel both the live request and network jobs queued before the lock.
  // Keep local note saves and other operations in the serial queue intact.
  void cancelWorkerRequest() {
    _workerEpoch++;
    _workerTransport?.close();
  }

  Future<T> _queueWorker<T>(Future<T> Function(int) operation) {
    final epoch = _workerEpoch;
    return _run((generation) {
      if (epoch != _workerEpoch) {
        throw const VaultException('本次同步已取消。', code: 'worker_cancelled');
      }
      return operation(generation);
    });
  }

  Future<({String? vault, int head})> checkWorker(WorkerConfig config) =>
      _queueWorker(
        (generation) => _withWorker(config, generation, (api) => api.status()),
      );
  Future<void> connectWorker(WorkerConfig config) =>
      _queueWorker((generation) async {
        await _syncWorker(config, generation);
        notifyListeners();
      });
  Future<void> syncWorker({bool poll = false}) => _queueWorker((generation) {
    final config = _worker?.config;
    if (config == null) {
      throw const VaultException('请重新配置 Cloudflare 同步。', code: 'worker_auth');
    }
    return _syncWorker(config, generation, poll: poll);
  });
  Future<void> disconnectWorker() => _run((generation) async {
    if (!unlocked) throw const VaultException('请先解锁保险箱。');
    final disk = _disk.copy()..workerEnvelope = null;
    await _store(disk, generation: generation);
    _checkGeneration(generation);
    _worker = null;
    _workerSyncedDisk = null;
    notifyListeners();
  });
  Future<void> bootstrapFromWorker(WorkerConfig config) =>
      _openWorker(config, replacing: false);
  Future<void> stageWorkerReplacement(WorkerConfig config) =>
      _openWorker(config, replacing: true);
  Future<void> unlockWithWorkerPassword(String password, WorkerConfig config) =>
      _queueWorker((generation) => _unlockWorker(password, config, generation));

  Future<void> syncFolder() =>
      _run((generation) => _syncFolder(generation, _FileReplica.selected));
  Future<void> bootstrapFromFolder() =>
      _run((generation) => _bootstrapFolder(generation, _FileReplica.selected));
  Future<void> unlockWithFolderPassword(String password) => _run(
    (generation) => _unlockFolder(password, generation, _FileReplica.selected),
  );
  Future<void> syncDocuments() => _run((generation) async {
    if (_bridge.name == 'vault/apple' && (Platform.isIOS || Platform.isMacOS)) {
      await _checkDevice(generation);
    }
    await _syncFolder(generation, _FileReplica.documents);
  });
  Future<void> bootstrapFromDocuments() => _openDocuments(replacing: false);
  Future<void> stageICloudReplacement() => _openDocuments(replacing: true);

  Future<void> _openDocuments({required bool replacing}) {
    final attempt = _importGeneration;
    return _run((generation) async {
      void stillWanted() {
        if (_importGeneration != attempt) {
          throw const VaultException('已取消打开秘箱。', code: 'import_cancelled');
        }
      }

      stillWanted();
      try {
        await _bootstrapFolder(
          generation,
          _FileReplica.documents,
          beforeStage: stillWanted,
          replacing: replacing,
        );
      } finally {
        stillWanted();
      }
    });
  }

  Future<void> unlockWithDocumentsPassword(String password) => _run(
    (generation) => _unlockFolder(password, generation, _FileReplica.documents),
  );
  Future<void> sync() => _run(_synchronize);
  Future<void> bootstrapFromCloud() => _run(_bootstrapCloud);
  Future<bool> exportBackupFile() => _run(_exportBackupFile);
  Future<String?> pickBackupFile() => _run(_pickBackupFile);
  Future<void> createBackup() => _run(_createSnapshot);
  Future<List<VaultBackup>> listBackups() => _run(_backups);
  Future<AiProviderConfig?> aiProviderConfig() => _run((_) async {
    if (!unlocked) throw const VaultException('请先解锁保险箱。');
    final record = _items[_AiProviderRecord.primaryId(_disk)];
    return record is _AiProviderRecord ? record.config : null;
  });

  Future<bool> applyPersonalAiConfig() => _run((generation) async {
    if (!unlocked || _state == null) return false;
    final String? seed;
    try {
      seed = await _bridge.invokeMethod<String>('readAiPersonalKey');
    } on MissingPluginException {
      return false;
    }
    if (seed == null || seed.isEmpty) return false;
    _checkGeneration(generation);
    final missing = !_disk.records.containsKey(
      _AiProviderRecord.primaryId(_disk),
    );
    if (missing) {
      const defaults = AiProviderConfig.defaults;
      await _writeAiConfig(
        AiProviderConfig(
          provider: defaults.provider,
          baseUrl: defaults.baseUrl,
          model: defaults.model,
          apiKey: seed,
        ),
        generation,
        initial: true,
      );
    }
    _checkGeneration(generation);
    await _bridge.invokeMethod<void>('finishAiPersonalKey');
    return missing;
  });

  Future<void> saveAiProviderConfig(AiProviderConfig config) => _run((
    generation,
  ) async {
    if (!unlocked) throw const VaultException('请先解锁保险箱。');
    final clean = AiProviderConfig(
      provider: config.provider.trim(),
      baseUrl: config.baseUrl.trim(),
      model: config.model.trim(),
      apiKey: config.apiKey.trim(),
    );
    if (!clean.validEndpoint || clean.provider.isEmpty || clean.model.isEmpty) {
      throw const VaultException('请填写厂商、HTTPS 接口地址和模型名称。');
    }
    await _writeAiConfig(clean, generation);
  });

  Future<QiniuBackupConfig?> qiniuConfig() =>
      _run((_) async => unlocked ? _currentQiniu : _recoveryQiniu);
  List<QiniuBackupConfig> get qiniuConfigConflicts => _items.values
      .whereType<_QiniuRecord>()
      .where(
        (record) =>
            !record.initial && record.id != _QiniuRecord.primaryId(_disk),
      )
      .map((record) => record.config)
      .toList();
  Future<void> configureQiniu({
    required String bucket,
    required String downloadDomain,
    required String accessKey,
    required String secretKey,
  }) => _run((generation) async {
    final config = QiniuBackupConfig(
      bucket: bucket.trim(),
      downloadDomain: downloadDomain.trim(),
      accessKey: accessKey.trim(),
      secretKey: secretKey.trim(),
    );
    if (config.bucket.isEmpty ||
        config.accessKey.isEmpty ||
        config.secretKey.isEmpty) {
      throw const VaultException('请输入七牛存储空间及访问密钥。');
    }
    if (!hasVault && initialized) {
      _recoveryQiniu = config;
    } else {
      await _saveQiniu(_QiniuRecord.primary(_disk, config), generation);
    }
  });
  Future<void> clearQiniuConfig() {
    _recoveryQiniu = null;
    if (!hasVault) return Future.value();
    return _run((generation) async {
      final key = _unlockedKey;
      final records = _items.values.whereType<_QiniuRecord>();
      if (records.isEmpty) return;
      final disk = _disk.copy();
      for (final record in records) {
        disk.records[record.id] = await _encryptItem(
          disk,
          key,
          record.id,
          null,
        );
      }
      await _publish(disk, key, generation);
    });
  }

  Future<void> createQiniuBackup() => _run(_writeQiniu);
  Future<void> confirmQiniuBackup(QiniuRemovalWarning review) =>
      _run((generation) => _writeQiniu(generation, review));
  Future<List<VaultBackup>> listQiniuBackups() => _run(_qiniuBackups);
  Future<VaultBackupContents> previewBackupContents(String id) =>
      _run((generation) async {
        final key = _unlockedKey;
        final snapshot = await _loadSnapshot(id, key);
        final view = await _readLibrary(snapshot, key);
        _checkGeneration(generation);
        return (
          platforms: view.sortedPlatforms,
          accounts: List<VaultAccount>.unmodifiable(view.accounts),
          notes: List<VaultNote>.unmodifiable(
            view.items.values.whereType<VaultNote>(),
          ),
          noteFolders: List<VaultNoteFolder>.unmodifiable(
            view.items.values.whereType<VaultNoteFolder>(),
          ),
        );
      });
  Future<List<VaultAccount>> previewBackup(String id) async =>
      (await previewBackupContents(id)).accounts;
  bool get hasRestorePoint => unlocked && _state?.restorePoint != null;
  String? get restorePointId =>
      hasRestorePoint ? 'local/${_hash(_disk.restorePoint!)}' : null;

  Future<void> restoreBackup(
    String id, {
    String? accountId,
    String? assetId,
    String? noteId,
    bool asCopy = false,
  }) => _run(
    (generation) =>
        _restoreSnapshot(generation, id, accountId, assetId, noteId, asCopy),
  );
  Future<void> bootstrapFromBackup(String id) {
    final attempt = _importGeneration;
    return _run((generation) => _bootstrapSnapshot(generation, id, attempt));
  }
}
