part of 'vault.dart';

class VaultChecklistItem {
  const VaultChecklistItem({
    required this.id,
    required this.text,
    this.checked = false,
  });
  final String id, text;
  final bool checked;
  static String newId() => _newUuid();

  Map<String, dynamic> _toMap() => {'id': id, 'text': text, 'checked': checked};
  factory VaultChecklistItem._fromMap(Map data) => VaultChecklistItem(
    id: data['id'] as String,
    text: data['text'] as String,
    checked: data['checked'] as bool,
  );
}

class VaultNoteFolder implements _CopyableItem {
  const VaultNoteFolder({required this.id, required this.name, this.lockHash});
  @override
  final String id;
  final String name;
  final String? lockHash;
  static String newId() => _newUuid();

  @override
  Map<String, dynamic> _toMap() => {
    'kind': 'noteFolder',
    'id': id,
    'name': name,
    'lock': ?lockHash,
  };
  @override
  VaultNoteFolder _conflictCopy(String id) =>
      VaultNoteFolder(id: id, name: '$name（冲突副本）', lockHash: lockHash);
}

class VaultNote implements _CopyableItem {
  VaultNote({
    required this.id,
    required this.createdAt,
    required this.updatedAt,
    this.title = '',
    this.body = '',
    Iterable<VaultChecklistItem> checklist = const [],
    Iterable<VaultVoiceClip> voiceClips = const [],
    this.folderId,
    this.lockHash,
    this.folderLockHash,
    this.pinned = false,
    this.deletedAt,
  }) : checklist = List.unmodifiable(checklist),
       voiceClips = List.unmodifiable(voiceClips);

  @override
  final String id;
  final String title, body;
  final List<VaultChecklistItem> checklist;
  final List<VaultVoiceClip> voiceClips;
  static const int maxVoiceClips = 8;
  static const int maxVoiceBytes = 8 * 1024 * 1024;
  final String? folderId;
  final String? lockHash;
  // Retain inherited protection if a folder deletion arrives ahead of its children.
  final String? folderLockHash;
  final bool pinned;
  final DateTime createdAt, updatedAt;
  final DateTime? deletedAt;
  static String newId() => _newUuid();

  String get displayTitle {
    if (title.trim().isNotEmpty) return title.trim();
    for (final line in LineSplitter.split(body)) {
      if (line.trim().isNotEmpty) return line.trim();
    }
    for (final item in checklist) {
      if (item.text.trim().isNotEmpty) return item.text.trim();
    }
    return tr('无标题备忘录', 'Untitled note');
  }

  VaultNote copyWith({
    String? id,
    String? title,
    String? body,
    List<VaultChecklistItem>? checklist,
    List<VaultVoiceClip>? voiceClips,
    String? folderId,
    bool clearFolder = false,
    bool? pinned,
    DateTime? createdAt,
    DateTime? updatedAt,
    DateTime? deletedAt,
    bool clearDeletedAt = false,
  }) => VaultNote(
    id: id ?? this.id,
    title: title ?? this.title,
    body: body ?? this.body,
    checklist: checklist ?? this.checklist,
    voiceClips: voiceClips ?? this.voiceClips,
    folderId: clearFolder ? null : folderId ?? this.folderId,
    lockHash: lockHash,
    folderLockHash: folderLockHash,
    pinned: pinned ?? this.pinned,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: clearDeletedAt ? null : deletedAt ?? this.deletedAt,
  );

  VaultNote _protectedBy(String? direct, String? inherited) =>
      direct == lockHash && inherited == folderLockHash
      ? this
      : VaultNote(
          id: id,
          title: title,
          body: body,
          checklist: checklist,
          voiceClips: voiceClips,
          folderId: folderId,
          lockHash: direct,
          folderLockHash: inherited,
          pinned: pinned,
          createdAt: createdAt,
          updatedAt: updatedAt,
          deletedAt: deletedAt,
        );

  @override
  VaultNote _conflictCopy(String id) => copyWith(id: id, title: '$title（冲突副本）');

  @override
  Map<String, dynamic> _toMap() => {
    'kind': voiceClips.isEmpty ? 'note' : 'voiceNote',
    if (voiceClips.isNotEmpty)
      'clips': [for (final clip in voiceClips) clip._toMap()],
    'id': id,
    'title': title,
    'body': body,
    'checklist': [for (final line in checklist) line._toMap()],
    'folderId': folderId,
    'lock': ?lockHash,
    'folderLock': ?folderLockHash,
    'pinned': pinned,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    'deletedAt': deletedAt?.toUtc().toIso8601String(),
  };

  factory VaultNote._fromMap(Map data) => VaultNote(
    id: data['id'] as String,
    title: data['title'] as String,
    body: data['body'] as String,
    voiceClips: ((data['clips'] as List?) ?? const []).cast<Map>().map(
      VaultVoiceClip._reference,
    ),
    checklist: (data['checklist'] as List).cast<Map>().map(
      VaultChecklistItem._fromMap,
    ),
    folderId: data['folderId'] as String?,
    lockHash: data['lock'] as String?,
    folderLockHash: data['folderLock'] as String?,
    pinned: data['pinned'] as bool,
    createdAt: DateTime.parse(data['createdAt'] as String),
    updatedAt: DateTime.parse(data['updatedAt'] as String),
    deletedAt: data['deletedAt'] == null
        ? null
        : DateTime.parse(data['deletedAt'] as String),
  );
}

// User-visible contents determine conflicts. Independently recording the same
// change at different times does not require a second note.
String _mergeContent(_VaultItem? item) {
  final data = item?._toMap();
  if (item is VaultNote) {
    data!.remove('updatedAt');
    data.remove('createdAt');
    data['deletedAt'] = item.deletedAt != null;
  } else if (item is VaultAccount && item.platformId.isNotEmpty) {
    data!.remove('platform');
  }
  return jsonEncode(data);
}

// Deletions keep their established precedence. An installation seed may only
// initialize a setting; a user's concurrent explicit credential always wins.
int _mergePriority(_VaultItem? item) => switch (item) {
  null => 5,
  VaultNote(deletedAt: != null, lockHash: != null) => 4,
  VaultNote(deletedAt: != null) => 3,
  VaultNote(lockHash: != null) || VaultNoteFolder(lockHash: != null) => 2,
  _QiniuRecord(initial: true) => 0,
  _AiProviderRecord(initial: true) => 0,
  _ => 1,
};

bool _isInstallationSeed(_VaultItem? item) =>
    item is _QiniuRecord && item.initial;
