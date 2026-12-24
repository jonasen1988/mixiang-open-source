part of 'vault.dart';

class VaultException implements Exception {
  const VaultException(this.message, {this.code});
  final String? code;
  final String message;
  @override
  String toString() => message;
}

class VaultBackup {
  const VaultBackup(this.id, this.createdAt, {this.notice});
  final String? notice;
  final String id;
  final DateTime createdAt;
}

typedef VaultEditorDraft = ({
  VaultAccount account,
  VaultAccount? baseline,
  Map<String, dynamic> form,
});

typedef VaultBackupContents = ({
  List<VaultPlatform> platforms,
  List<VaultAccount> accounts,
  List<VaultNote> notes,
  List<VaultNoteFolder> noteFolders,
});

abstract interface class _VaultItem {
  String get id;
  Map<String, dynamic> _toMap();
}

abstract interface class _CopyableItem implements _VaultItem {
  _CopyableItem _conflictCopy(String newId);
}

String _uuidFromBytes(List<int> bytes) {
  final hex = bytes
      .take(16)
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
      '${hex.substring(16, 20)}-${hex.substring(20)}';
}

String _newUuid() {
  final bytes = _randomBytes(16);
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  return _uuidFromBytes(bytes);
}

String _conflictCopyId(String source) {
  final hex = _hash('keyfolio-conflict-copy-v1/$source');
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '5${hex.substring(13, 16)}-8${hex.substring(17, 20)}-${hex.substring(20, 32)}';
}

String? _storedDate(DateTime? date, bool dateOnly) {
  if (date == null) return null;
  return dateOnly
      ? DateTime(
          date.year,
          date.month,
          date.day,
        ).toIso8601String().split('T').first
      : date.toUtc().toIso8601String();
}

DateTime? _readDate(String? date) =>
    date == null ? null : DateTime.parse(date).toLocal();

class VaultPlatform implements _VaultItem {
  const VaultPlatform({required this.id, required this.name});
  @override
  final String id;
  final String name;
  static String newId() => _newUuid();

  // Weak keys keep the derived terms scoped to this immutable platform, not
  // its ID. Renaming or dropping a vault cannot reuse a previous name.
  static final _indexes = Expando<_PlatformIndex>();
  _PlatformIndex get _index => _indexes[this] ??= _indexPlatform(name);

  String? get indexKey {
    final key = _index.sortKey;
    return _platformSortGroup(key) == 2 ? null : key[0].toUpperCase();
  }

  bool matchesName(String query) {
    final needle = query.trim().toLowerCase();
    return needle.isEmpty || _index.terms.any((term) => term.contains(needle));
  }

  @override
  Map<String, dynamic> _toMap() => {'kind': 'platform', 'id': id, 'name': name};
}

enum AssetAdvanceReminder {
  none(0),
  oneDay(1),
  sevenDays(7);

  const AssetAdvanceReminder(this.days);
  final int days;

  String get label => days == 0 ? '不提前提醒' : '提前 $days 天';
}

class VaultAsset {
  const VaultAsset({
    required this.id,
    required this.name,
    this.type = '',
    this.identifier = '',
    this.notes = '',
    this.expiresAt,
    this.expiryDateOnly = true,
    this.advanceReminder = AssetAdvanceReminder.none,
    this.memoId,
  });
  final String id, name, type, identifier, notes;
  // A stable reference, never a cached title or body from a protected note.
  final String? memoId;
  final DateTime? expiresAt;
  final bool expiryDateOnly;
  final AssetAdvanceReminder advanceReminder;
  VaultAsset withExpiry(DateTime date) => VaultAsset._fromMap({
    ..._toMap(),
    'expiresAt': _storedDate(date, expiryDateOnly),
  });

  static String newId() => _newUuid();

  Map<String, dynamic> _toMap() => {
    'id': id,
    'name': name,
    'type': type,
    'identifier': identifier,
    'memoId': ?memoId,
    'notes': notes,
    'expiresAt': _storedDate(expiresAt, expiryDateOnly),
    'expiryDateOnly': expiryDateOnly,
    if (expiresAt != null && advanceReminder != AssetAdvanceReminder.none)
      'advanceReminderDays': advanceReminder.days,
  };

  factory VaultAsset._fromMap(Map<String, dynamic> data) => VaultAsset(
    id: data['id'] as String,
    name: data['name'] as String,
    type: data['type'] as String? ?? '',
    identifier: data['identifier'] as String? ?? '',
    memoId: data['memoId'] as String?,
    notes: data['notes'] as String? ?? '',
    expiresAt: _readDate(data['expiresAt'] as String?),
    expiryDateOnly: data['expiryDateOnly'] as bool? ?? true,
    advanceReminder: AssetAdvanceReminder.values.firstWhere(
      (value) => value.days == data['advanceReminderDays'],
      orElse: () => AssetAdvanceReminder.none,
    ),
  );
}

class VaultAccount implements _CopyableItem {
  const VaultAccount({
    required this.id,
    this.platform = '',
    this.platformId = '',
    this.loginAccountId,
    this.assets = const [],
    this.label = '',
    this.username = '',
    this.password = '',
    this.website = '',
    this.notes = '',
    this.otpauthUri,
    this.expiresAt,
    this.expiryDateOnly = true,
    this.expiryLabel = '账户',
  });

  @override
  final String id;

  /// Stable reference only. Credentials always belong to their own account.
  final String? loginAccountId;
  final String platformId,
      platform,
      label,
      username,
      password,
      website,
      notes,
      expiryLabel;
  final List<VaultAsset> assets;
  final String? otpauthUri;
  final DateTime? expiresAt;
  final bool expiryDateOnly;
  static String newId() => _newUuid();

  VaultAccount withAssets(List<VaultAsset> assets) => VaultAccount._fromMap({
    ..._toMap(),
    'assets': assets.map((asset) => asset._toMap()).toList(),
  });

  VaultAccount _withPlatform(VaultPlatform parent) => VaultAccount(
    id: id,
    platformId: parent.id,
    platform: parent.name,
    loginAccountId: loginAccountId,
    label: label,
    username: username,
    password: password,
    website: website,
    notes: notes,
    otpauthUri: otpauthUri,
    expiresAt: expiresAt,
    expiryDateOnly: expiryDateOnly,
    expiryLabel: expiryLabel,
    assets: assets,
  );

  bool _sameContent(VaultAccount? other) {
    if (other == null) return false;
    // The parent name is derived from its stable ID. A background rename is
    // not a concurrent edit of this account.
    final left = _toMap()..remove('platform');
    final right = other._toMap()..remove('platform');
    return jsonEncode(left) == jsonEncode(right);
  }

  @override
  VaultAccount _conflictCopy(String newId) => VaultAccount._fromMap({
    ..._toMap(),
    'id': newId,
    'label': '$label（冲突副本）',
  });

  @override
  Map<String, dynamic> _toMap() => {
    'kind': 'account',
    'id': id,
    'platformId': platformId,
    'platform': platform,
    'loginAccountId': ?loginAccountId,
    'label': label,
    'username': username,
    'password': password,
    'website': website,
    'notes': notes,
    'otpauthUri': otpauthUri,
    'expiresAt': _storedDate(expiresAt, expiryDateOnly),
    'expiryDateOnly': expiryDateOnly,
    'expiryLabel': expiryLabel,
    'assets': assets.map((asset) => asset._toMap()).toList(),
  };

  factory VaultAccount._fromMap(Map<String, dynamic> data) => VaultAccount(
    id: data['id'] as String,
    platform: data['platform'] as String? ?? '',
    platformId: data['platformId'] as String? ?? '',
    loginAccountId: data['loginAccountId'] as String?,
    assets: List.unmodifiable(
      (data['assets'] as List? ?? const []).map(
        (value) => VaultAsset._fromMap(value as Map<String, dynamic>),
      ),
    ),
    label: data['label'] as String? ?? '',
    username: data['username'] as String? ?? '',
    password: data['password'] as String? ?? '',
    website: data['website'] as String? ?? '',
    notes: data['notes'] as String? ?? '',
    otpauthUri: data['otpauthUri'] as String?,
    expiresAt: _readDate(data['expiresAt'] as String?),
    expiryDateOnly: data['expiryDateOnly'] as bool? ?? true,
    expiryLabel: data['expiryLabel'] as String? ?? '账户',
  );
}

/// Exclude the edited account, its dependents and any cycles introduced by
/// concurrent edits on other devices. Cache each path to keep the picker linear.
List<VaultAccount> loginAccountCandidates({
  required String accountId,
  required String platformId,
  required List<VaultAccount> accounts,
}) {
  final links = {for (final a in accounts) a.id: a.loginAccountId};
  final allowed = {accountId: false};

  bool canLink(VaultAccount account) {
    if (account.platformId == platformId) return false;
    final path = <String>[];
    String? id = account.id;
    while (id != null && !allowed.containsKey(id)) {
      // Reaching a node on this path again would form a cycle.
      allowed[id] = false;
      path.add(id);
      id = links[id];
    }
    final valid = id == null || allowed[id]!;
    for (final visited in path) {
      allowed[visited] = valid;
    }
    return valid;
  }

  return accounts.where(canLink).toList();
}

// The synced payload is immutable until a local edit. The CloudKit change tag is
// the version that edit was based on, including for offline changes and deletions.
class _Record {
  const _Record(
    this.payload, {
    this.version,
    this.dirty = true,
    this.basePayload,
  });
  final String payload;
  final String? version;
  final bool dirty;

  // Retain only the encrypted CloudKit base while offline changes are pending.
  // A successful upload replaces this record with a clean server version.
  final String? basePayload;
  _Record edited(String next, {bool account = false}) => _Record(
    next,
    version: version,
    basePayload: !account ? null : (dirty ? basePayload : payload),
  );
  Map<String, dynamic> toMap() => {
    'payload': payload,
    'version': version,
    'dirty': dirty,
    'basePayload': ?basePayload,
  };
  factory _Record.fromMap(Map data) => _Record(
    data['payload'] as String,
    version: data['version'] as String?,
    dirty: data['dirty'] as bool,
    basePayload: data['basePayload'] as String?,
  );
}

class _Disk {
  _Disk(
    this.header,
    this.records, {
    this.cloudAccount,
    this.biometric = false,
    this.deviceEnvelope,
    this.passwordlessPaused = false,
    this.maskPasswords = true,
    this.noteSearchGrant,
    this.recoveryArchive,
    this.pendingSnapshot,
    this.documentsIdentity,
    this.workerEnvelope,
    Set<String>? fileSources,
    Map<String, String>? folderNodes,
    Map<String, String>? folderApplied,
    this.restorePoint,
    this.qiniuWitness,
  }) : fileSources = fileSources ?? {},
       folderNodes = folderNodes ?? {},
       folderApplied = folderApplied ?? {};
  // Immutable, authenticated ciphertext revisions and the payload digests last
  // materialized locally. CloudKit uses independent change tags.
  Map<String, String> folderNodes;
  Map<String, String> folderApplied;
  // Device-only. Keep one encrypted manifest (without an old password envelope)
  // and the digest of the last Qiniu upload acknowledged on this device.
  String? restorePoint, qiniuWitness;
  final Set<String> fileSources;
  String? documentsIdentity;
  // AEAD-sealed local-only transport credential and acknowledged cursor.
  String? workerEnvelope;
  _Record header;
  final Map<String, _Record> records;
  String? cloudAccount;
  bool biometric;
  // Device settings stay out of the shared header, records and snapshots.
  String? deviceEnvelope;
  bool passwordlessPaused;
  bool maskPasswords;
  // Authenticated, local to this vault file and excluded from backups and sync.
  String? noteSearchGrant;
  String? recoveryArchive;
  // A snapshot restored on a fresh install can only be opened after entering
  // the original master password or recovery key.
  String? pendingSnapshot;

  _Disk copy() => _Disk(
    header,
    Map.of(records),
    cloudAccount: cloudAccount,
    biometric: biometric,
    deviceEnvelope: deviceEnvelope,
    passwordlessPaused: passwordlessPaused,
    maskPasswords: maskPasswords,
    noteSearchGrant: noteSearchGrant,
    recoveryArchive: recoveryArchive,
    pendingSnapshot: pendingSnapshot,
    documentsIdentity: documentsIdentity,
    workerEnvelope: workerEnvelope,
    fileSources: Set.of(fileSources),
    folderNodes: Map.of(folderNodes),
    folderApplied: Map.of(folderApplied),
    restorePoint: restorePoint,
    qiniuWitness: qiniuWitness,
  );
  Map<String, dynamic> toMap() => {
    'format': 1,
    'header': header.toMap(),
    'records': records.map((id, record) => MapEntry(id, record.toMap())),
    'cloudAccount': cloudAccount,
    'biometric': biometric,
    'deviceEnvelope': ?deviceEnvelope,
    if (passwordlessPaused) 'passwordlessPaused': true,
    if (!maskPasswords) 'maskPasswords': false,
    'noteSearchGrant': ?noteSearchGrant,
    'recoveryArchive': ?recoveryArchive,
    'pendingSnapshot': pendingSnapshot,
    if (documentsIdentity != null) 'documentsIdentity': documentsIdentity,
    'workerEnvelope': ?workerEnvelope,
    if (folderNodes.isNotEmpty || fileSources.isNotEmpty)
      'fileSources': fileSources.toList()..sort(),
    if (folderNodes.isNotEmpty) 'folderNodes': folderNodes,
    if (folderApplied.isNotEmpty) 'folderApplied': folderApplied,
    'restorePoint': ?restorePoint,
    'qiniuWitness': ?qiniuWitness,
  };
  factory _Disk.fromMap(Map<String, dynamic> data) {
    _checkFormat(data);
    return _Disk(
      _Record.fromMap(data['header'] as Map),
      (data['records'] as Map<String, dynamic>).map(
        (id, record) => MapEntry(id, _Record.fromMap(record as Map)),
      ),
      cloudAccount: data['cloudAccount'] as String?,
      biometric: data['biometric'] as bool? ?? false,
      deviceEnvelope: data['deviceEnvelope'] as String?,
      passwordlessPaused: data['passwordlessPaused'] == true,
      maskPasswords: data['maskPasswords'] != false,
      noteSearchGrant: data['noteSearchGrant'] as String?,
      recoveryArchive: data['recoveryArchive'] as String?,
      pendingSnapshot: data['pendingSnapshot'] as String?,
      documentsIdentity: data['documentsIdentity'] as String?,
      workerEnvelope: data['workerEnvelope'] is String
          ? data['workerEnvelope'] as String
          : null,
      fileSources:
          (data['fileSources'] as List?)?.cast<String>().toSet() ??
          ((data['folderNodes'] as Map?)?.isNotEmpty == true
              ? {_FileReplica.selected.name}
              : {}),
      folderNodes: (data['folderNodes'] as Map?)?.cast<String, String>(),
      folderApplied: (data['folderApplied'] as Map?)?.cast<String, String>(),
      restorePoint: data['restorePoint'] as String?,
      qiniuWitness: data['qiniuWitness'] as String?,
    );
  }

  Map<String, dynamic> get keys =>
      jsonDecode(header.payload) as Map<String, dynamic>;
  String get id => keys['id'] as String;
}

void _checkFormat(Map data) {
  if (data['format'] != 1) throw const VaultException('无法读取此版本的密码库，请更新应用。');
}
