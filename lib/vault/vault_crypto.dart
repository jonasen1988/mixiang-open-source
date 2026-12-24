part of 'vault.dart';

SecretKey _secret(List<int> bytes) =>
    SecretKeyData(bytes, overwriteWhenDestroyed: true);

const _rounds = 600000;
const _printableMasterPolicy = [1];
final _aes = AesGcm.with256bits();
final _random = Random.secure();
Uint8List _randomBytes(int length) =>
    Uint8List.fromList(List.generate(length, (_) => _random.nextInt(256)));

Future<String> _seal(SecretKey key, List<int> bytes, String context) async {
  final box = await _aes.encrypt(
    bytes,
    secretKey: key,
    aad: utf8.encode(context),
  );
  return base64.encode(box.concatenation());
}

Future<List<int>> _open(SecretKey key, String data, String context) {
  final bytes = base64.decode(data);
  if (bytes.length < 28) throw const FormatException();
  final box = SecretBox.fromConcatenation(
    bytes,
    nonceLength: 12,
    macLength: 16,
  );
  return _aes.decrypt(box, secretKey: key, aad: utf8.encode(context));
}

String _headerContext(Map keys) => jsonEncode([
  'keyfolio-header-1',
  keys['id'],
  keys['revision'],
  keys['salt'],
  keys['rounds'],
  keys['pass'],
  keys['recovery'],
]);

Future<void> _verifyHeader(SecretKey key, Map keys) async {
  _checkFormat(keys);
  final policy = await _open(key, keys['auth'] as String, _headerContext(keys));
  if (policy.isNotEmpty && !listEquals(policy, _printableMasterPolicy)) {
    throw const VaultException('不支持此主密码策略，请更新应用。');
  }
}

Future<_Record> _encryptItem(
  _Disk disk,
  SecretKey key,
  String id,
  _VaultItem? item,
) async {
  final content = jsonEncode(item?._toMap());
  final payload = await _seal(
    key,
    utf8.encode(content),
    '${disk.id}/account/$id',
  );
  return disk.records[id]?.edited(payload, account: item is VaultAccount) ??
      _Record(payload);
}

Future<_VaultItem?> _decryptItem(
  _Disk disk,
  SecretKey key,
  String id,
  _Record record,
) async {
  final clear = await _open(key, record.payload, '${disk.id}/account/$id');
  final content = jsonDecode(utf8.decode(clear));
  if (content == null) return null;
  final data = content as Map<String, dynamic>;
  final _VaultItem item = switch (data['kind']) {
    'platform' => VaultPlatform(
      id: data['id'] as String,
      name: data['name'] as String,
    ),
    null || 'account' => VaultAccount._fromMap(data),
    'note' || 'voiceNote' => VaultNote._fromMap(data),
    'service' => switch (data['service']) {
      'qiniu' => _QiniuRecord(
        data['id'] as String,
        QiniuBackupConfig._fromMap(data['values'] as Map),
        initial: data['initial'] == true,
      ),
      'ai' => _AiProviderRecord(data),
      _ => throw const VaultException('无法读取此服务配置，请更新应用。'),
    },
    'voicePart' => _VoicePart._fromMap(data),
    'noteFolder' => VaultNoteFolder(
      id: data['id'] as String,
      name: data['name'] as String,
      lockHash: data['lock'] as String?,
    ),
    _ => throw const VaultException('不支持此记录版本，请更新应用。'),
  };
  if (item.id != id) throw const VaultException('记录校验失败。');
  return item;
}

final _hanRuns = RegExp(r'[\u3400-\u9fff\uf900-\ufaff]+');

Iterable<String> _platformSyllables(String run) {
  try {
    // Resolve polyphonic words as a unit for both ordering and initials.
    return pinyin.PinyinHelper.getPinyin(run).split(' ');
  } on pinyin.PinyinException {
    // Keep unknown characters and still transliterate their neighbours.
    final simplified = pinyin.ChineseHelper.convertToSimplifiedChinese(run);
    return simplified.split('').map((character) {
      final readings = pinyin.PinyinHelper.convertToPinyinArray(
        character,
        pinyin.PinyinFormat.WITHOUT_TONE,
      );
      return readings.isEmpty ? character : readings.first;
    });
  }
}

/// Build these on demand and retain them only for the open search screen.
List<String> vaultSearchTerms(String text) => _indexPlatform(text).terms;

typedef _PlatformIndex = ({String sortKey, List<String> terms});

_PlatformIndex _indexPlatform(String name) {
  final literal = name.trim().toLowerCase();
  if (!_hanRuns.hasMatch(literal)) return (sortKey: literal, terms: [literal]);
  final initials = StringBuffer();
  final full = literal.splitMapJoin(
    _hanRuns,
    onMatch: (match) {
      final word = StringBuffer();
      for (final syllable in _platformSyllables(match[0]!)) {
        if (syllable.isEmpty) continue;
        initials.write(syllable[0]);
        word.write(syllable);
      }
      return word.toString();
    },
    onNonMatch: (part) {
      initials.write(part);
      return part;
    },
  );
  // Keep spaces in the sort key, but let "alyecs" find "阿里云 ECS".
  final short = initials.toString();
  return (
    sortKey: full,
    terms: [
      literal,
      full,
      short,
      if (full.contains(' ')) ...[
        full.replaceAll(' ', ''),
        short.replaceAll(' ', ''),
      ],
    ],
  );
}

int _platformSortGroup(String key) {
  if (key.isEmpty) return 2;
  final first = key.codeUnitAt(0);
  if (first >= 0x30 && first <= 0x39) return 0;
  if (first >= 0x61 && first <= 0x7a) return 1;
  return 2;
}

class _Library {
  final platforms = <String, VaultPlatform>{};
  final items = <String, _VaultItem>{};
  final accounts = <VaultAccount>[];
  bool repaired = false;
  bool searchLockedNotes = false;
  List<VaultPlatform> get sortedPlatforms {
    final sorted =
        [
          for (final platform in platforms.values)
            (platform: platform, key: platform._index.sortKey),
        ]..sort((a, b) {
          final group = _platformSortGroup(
            a.key,
          ).compareTo(_platformSortGroup(b.key));
          if (group != 0) return group;
          final key = a.key.compareTo(b.key);
          if (key != 0) return key;
          final name = a.platform.name.compareTo(b.platform.name);
          return name != 0 ? name : a.platform.id.compareTo(b.platform.id);
        });
    return List.unmodifiable(sorted.map((entry) => entry.platform));
  }
}

// Using a vault-keyed, case-insensitive name derives the same opaque platform
// ID on two independently upgraded devices without exposing the old name.
Future<String> _legacyPlatformId(SecretKey key, String name) async {
  final hash = digest.Hmac(digest.sha256, await key.extractBytes())
      .convert(
        utf8.encode(
          'keyfolio-platform-migration-v1/${name.trim().toLowerCase()}',
        ),
      )
      .bytes
      .toList();
  hash[6] = (hash[6] & 0x0f) | 0x50;
  hash[8] = (hash[8] & 0x3f) | 0x80;
  return _uuidFromBytes(hash);
}

Future<_Library> _readLibrary(_Disk disk, SecretKey key) async {
  final view = _Library();
  if (disk.noteSearchGrant case final grant?) {
    try {
      final flag = await _open(key, grant, '${disk.id}/note-search-v1');
      view.searchLockedNotes = listEquals(flag, const [1]);
    } on SecretBoxAuthenticationError {
      // Invalid local preference never makes locked notes searchable.
      disk.noteSearchGrant = null;
    } on FormatException {
      disk.noteSearchGrant = null;
    }
  }
  for (final entry in disk.records.entries) {
    final item = await _decryptItem(disk, key, entry.key, entry.value);
    if (item == null) continue;
    view.items[item.id] = item;
    if (item is VaultPlatform) view.platforms[item.id] = item;
  }
  for (final storedNote in view.items.values.whereType<VaultNote>().toList()) {
    final note = _withAudio(storedNote, view.items);
    view.items[note.id] = note;
    final folder = note.folderId;
    final missingFolder =
        folder != null && view.items[folder] is! VaultNoteFolder;
    if (missingFolder && !disk.records.containsKey(folder)) {
      throw const VaultException(
        '备忘录文件夹尚未同步完成，请稍后重试。',
        code: 'folder_downloading',
      );
    }
    if (missingFolder && view.items.containsKey(folder)) {
      throw const VaultException('备忘录的文件夹关联无效。');
    }
    // A folder deletion can arrive before a peer's offline addition or edit.
    final corrected = _retainNoteProtection(
      missingFolder ? note.copyWith(clearFolder: true) : note,
      note,
      view.items,
    );
    if (identical(corrected, note)) continue;
    disk.records[note.id] = await _encryptItem(disk, key, note.id, corrected);
    view.items[note.id] = corrected;
    view.repaired = true;
  }
  final accounts = view.items.values.whereType<VaultAccount>().toList()
    ..sort((a, b) => a.id.compareTo(b.id));
  for (final account in accounts) {
    final legacy = account.platformId.isEmpty;
    final fallback = account.platform.trim().isEmpty
        ? '未命名平台'
        : account.platform.trim();
    final id = legacy
        ? await _legacyPlatformId(key, fallback)
        : account.platformId;
    var platform = view.platforms[id];
    if (platform == null) {
      if (view.items.containsKey(id)) throw const VaultException('账户的平台关联无效。');
      if (!legacy && !disk.records.containsKey(id)) {
        throw const VaultException(
          '账户所属平台尚未同步完成，请稍后重试。',
          code: 'folder_downloading',
        );
      }
      // A new account can arrive concurrently with deletion of its previously
      // empty platform. Keep the account attached to the original platform ID.
      platform = VaultPlatform(id: id, name: fallback);
      disk.records[id] = await _encryptItem(disk, key, id, platform);
      view.platforms[id] = platform;
      view.items[id] = platform;
      view.repaired = true;
    }
    final linked = account._withPlatform(platform);
    if (legacy) {
      disk.records[account.id] = await _encryptItem(
        disk,
        key,
        account.id,
        linked,
      );
      view.items[account.id] = linked;
      view.repaired = true;
    }
    view.accounts.add(linked);
  }
  view.accounts.sort((a, b) {
    final platform = a.platform.toLowerCase().compareTo(
      b.platform.toLowerCase(),
    );
    if (platform != 0) return platform;
    final label = a.label.compareTo(b.label);
    return label == 0 ? a.username.compareTo(b.username) : label;
  });
  return view;
}
