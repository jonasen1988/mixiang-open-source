part of 'vault.dart';

const _voicePartBytes = 256 * 1024;

class VaultVoiceClip {
  factory VaultVoiceClip({
    required String id,
    required List<int> bytes,
    required String mimeType,
    required int durationMs,
  }) {
    if (bytes.isEmpty || bytes.length > maxBytes) {
      throw const VaultException('单段录音须在 4 MiB 以内。');
    }
    final copy = Uint8List.fromList(bytes).asUnmodifiableView();
    return VaultVoiceClip._(
      id,
      mimeType,
      durationMs,
      copy.length,
      digest.sha256.convert(copy).toString(),
      copy,
    );
  }
  const VaultVoiceClip._(
    this.id,
    this.mimeType,
    this.durationMs,
    this.byteLength,
    this._hash,
    this._bytes,
  );
  final String id, mimeType, _hash;
  final int durationMs, byteLength;
  final Uint8List? _bytes;
  Uint8List get bytes =>
      _bytes ??
      (throw const VaultException('录音尚未下载完成。', code: 'folder_downloading'));
  static const int maxBytes = 4 * 1024 * 1024;
  static const int maxDurationMs = 10 * 60 * 1000;
  static String newId() => _newUuid();
  int get _partCount => (byteLength + _voicePartBytes - 1) ~/ _voicePartBytes;
  Iterable<String> get _partIds sync* {
    for (var index = 0; index < _partCount; index++) {
      yield _conflictCopyId('voice-v1/$id/$_hash/$index');
    }
  }

  Map<String, Object> _toMap() => {
    'id': id,
    'mime': mimeType,
    'durationMs': durationMs,
    'length': byteLength,
    'hash': _hash,
  };
  factory VaultVoiceClip._reference(Map row) => VaultVoiceClip._(
    row['id'] as String,
    row['mime'] as String,
    row['durationMs'] as int,
    row['length'] as int,
    row['hash'] as String,
    null,
  );
}

class _VoicePart implements _VaultItem {
  const _VoicePart(this.id, this.bytes);
  @override
  final String id;
  final Uint8List bytes;
  @override
  Map<String, dynamic> _toMap() => {
    'kind': 'voicePart',
    'id': id,
    'data': base64.encode(bytes),
  };
  factory _VoicePart._fromMap(Map row) {
    final bytes = base64.decode(row['data'] as String);
    if (bytes.isEmpty || bytes.length > _voicePartBytes) {
      throw const VaultException('录音分片大小无效。');
    }
    return _VoicePart(row['id'] as String, bytes);
  }
}

void _validateClips(VaultNote note) {
  final ids = <String>{};
  var total = 0;
  for (final clip in note.voiceClips) {
    if (!_recordSlotPattern.hasMatch('record-${clip.id}') ||
        !ids.add(clip.id) ||
        !_hashPattern.hasMatch(clip._hash) ||
        clip.mimeType.isEmpty ||
        clip.mimeType.length > 80 ||
        clip.durationMs < 0 ||
        clip.durationMs > VaultVoiceClip.maxDurationMs ||
        clip.byteLength <= 0 ||
        clip.byteLength > VaultVoiceClip.maxBytes) {
      throw const VaultException('录音格式、大小或时长无效。');
    }
    total += clip.byteLength;
  }
  if (ids.length > VaultNote.maxVoiceClips || total > VaultNote.maxVoiceBytes) {
    throw const VaultException('每则备忘录最多 8 段录音，合计不超过 8 MiB。');
  }
}

Future<void> _storeVoiceParts(
  VaultNote note,
  _Disk disk,
  SecretKey key,
  Map<String, _VaultItem> existing,
) async {
  for (final clip in note.voiceClips) {
    var offset = 0;
    for (final id in clip._partIds) {
      final end = min(offset + _voicePartBytes, clip.byteLength);
      final chunk = Uint8List.sublistView(clip.bytes, offset, end);
      final previous = existing[id];
      if (previous != null &&
          (previous is! _VoicePart || !listEquals(previous.bytes, chunk))) {
        throw const VaultException('录音分片校验失败。');
      }
      if (previous == null) {
        disk.records[id] = await _encryptItem(
          disk,
          key,
          id,
          _VoicePart(id, chunk),
        );
      }
      offset = end;
    }
  }
}

VaultNote _withAudio(VaultNote note, Map<String, _VaultItem> items) {
  if (note.voiceClips.isEmpty) return note;
  _validateClips(note);
  final clips = <VaultVoiceClip>[];
  for (final clip in note.voiceClips) {
    final bytes = BytesBuilder(copy: false);
    for (final id in clip._partIds) {
      final part = items[id];
      if (part == null) {
        throw const VaultException('录音正在同步，请稍后重试。', code: 'folder_downloading');
      }
      if (part is! _VoicePart) throw const VaultException('录音分片标识无效。');
      bytes.add(part.bytes);
    }
    final joined = bytes.takeBytes();
    if (joined.length != clip.byteLength ||
        digest.sha256.convert(joined).toString() != clip._hash) {
      throw const VaultException('录音完整性校验失败。');
    }
    clips.add(
      VaultVoiceClip._(
        clip.id,
        clip.mimeType,
        clip.durationMs,
        clip.byteLength,
        clip._hash,
        joined.asUnmodifiableView(),
      ),
    );
  }
  return note.copyWith(voiceClips: clips);
}
