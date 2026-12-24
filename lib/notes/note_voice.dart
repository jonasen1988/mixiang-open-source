part of 'notes_page.dart';

const _voiceChannel = MethodChannel('vault/voice');
final _voiceActive = Expando<_VoicePanelState>();
final _voiceTokens = <String, _VoicePanelState>{};

enum _VoiceAction { record, play, transcribe }

class _VoicePanel extends StatefulWidget {
  const _VoicePanel({required this.draft});
  final _NoteDraft draft;
  @override
  State<_VoicePanel> createState() => _VoicePanelState();
}

class _VoicePanelState extends State<_VoicePanel>
    with AutomaticKeepAliveClientMixin {
  _VoiceAction? action;
  String? token, selected, error, transcript;
  bool recording = false;
  Timer? clock;
  final elapsed = Stopwatch();
  Future<void>? running;
  Future<void>? finishing;
  @override
  bool get wantKeepAlive => action != null || transcript != null;

  @override
  void initState() {
    super.initState();
    _voiceChannel.setMethodCallHandler((call) async {
      if (call.method == 'recordingStarted') {
        final panel = _voiceTokens[(call.arguments as Map)['token']];
        panel?._didStart();
      }
    });
  }

  void _didStart() {
    if (!mounted || action != _VoiceAction.record) return;
    setState(() => recording = true);
    elapsed
      ..reset()
      ..start();
    clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  String _time(int ms) {
    final seconds = ms ~/ 1000;
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  int get _available =>
      VaultNote.maxVoiceBytes -
      widget.draft.value.voiceClips.fold<int>(
        0,
        (n, clip) => n + clip.byteLength,
      );

  void _begin(_VoiceAction next, [VaultVoiceClip? clip]) {
    if (action != null || !widget.draft.vault.unlocked) return;
    final t = VaultVoiceClip.newId();
    final vault = widget.draft.vault;
    setState(() {
      action = next;
      selected = clip?.id;
      token = t;
      error = null;
      transcript = null;
    });
    updateKeepAlive();
    _voiceTokens[t] = this;
    _voiceActive[vault] = this;
    running = _perform(next, t, clip);
  }

  Future<void> _perform(
    _VoiceAction next,
    String t,
    VaultVoiceClip? clip,
  ) async {
    final draft = widget.draft;
    final vault = draft.vault;
    bool valid() =>
        mounted && token == t && vault.unlocked && !draft._discarded;
    try {
      if (next == _VoiceAction.record) {
        final payload = await _voiceChannel.invokeMapMethod<String, dynamic>(
          'record',
          {
            'token': t,
            'maxBytes': _available.clamp(0, VaultVoiceClip.maxBytes),
          },
        );
        if (!valid() || payload == null || draft.value.deletedAt != null) {
          return;
        }
        final recorded = VaultVoiceClip(
          id: VaultVoiceClip.newId(),
          bytes: payload['bytes'] as Uint8List,
          durationMs: payload['durationMs'] as int,
          mimeType: 'audio/mp4',
        );
        draft.change(
          draft.value.copyWith(
            voiceClips: [...draft.value.voiceClips, recorded],
          ),
        );
      } else if (next == _VoiceAction.play) {
        await _voiceChannel.invokeMethod<void>('play', {
          'token': t,
          'bytes': clip!.bytes,
        });
      } else {
        final result = await _voiceChannel.invokeMethod<String>('transcribe', {
          'token': t,
          'bytes': clip!.bytes,
        });
        if (valid() &&
            result != null &&
            result.trim().isNotEmpty &&
            draft.value.voiceClips.any((c) => c.id == clip.id)) {
          setState(() => transcript = result.trim());
        }
      }
    } catch (e) {
      if (valid() && !(e is PlatformException && e.code == 'voice_cancelled')) {
        setState(
          () => error = e is MissingPluginException
              ? tr(
                  '此设备未启用语音备忘录。',
                  'Voice notes are unavailable on this device.',
                )
              : displayError(e),
        );
      }
    } finally {
      _voiceTokens.remove(t);
      if (_voiceActive[vault] == this) _voiceActive[vault] = null;
      if (mounted && token == t) {
        clock?.cancel();
        elapsed.stop();
        setState(() {
          action = null;
          token = null;
          recording = false;
        });
        updateKeepAlive();
      }
    }
  }

  Future<void> finishForDeparture() {
    if (action == null) return Future.value();
    return finishing ??= _finish().whenComplete(() => finishing = null);
  }

  Future<void> _finish() async {
    final pending = running;
    final t = token;
    if (t != null) {
      await _voiceChannel.invokeMethod<void>(
        action == _VoiceAction.record && recording ? 'stopRecording' : 'cancel',
        {'token': t},
      );
    }
    await pending;
  }

  void _abandon() {
    final t = token;
    if (t == null) return;
    token = null;
    _voiceTokens.remove(t);
    final vault = widget.draft.vault;
    if (_voiceActive[vault] == this) _voiceActive[vault] = null;
    unawaited(
      _voiceChannel
          .invokeMethod<void>('cancel', {'token': t})
          .catchError((Object _) {}),
    );
  }

  @override
  void dispose() {
    _abandon();
    clock?.cancel();
    super.dispose();
  }

  Future<void> _transcribe(VaultVoiceClip clip) async {
    if (isAndroidDevice) {
      final vault = widget.draft.vault;
      final generation = vault.sessionGeneration;
      final agreed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('在本机转为中文？'),
          scrollable: true,
          content: const Text(
            '需要 Android 13 或更高版本及本机中文语音包。系统语音服务需要麦克风权限。'
            '如果服务不支持录音输入，可能会打开麦克风，秘箱会拒绝使用该结果。'
            '转写仅在本机进行。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('开始转写'),
            ),
          ],
        ),
      );
      if (!mounted ||
          agreed != true ||
          !vault.unlocked ||
          generation != vault.sessionGeneration) {
        return;
      }
    }
    _begin(_VoiceAction.transcribe, clip);
  }

  Future<void> _remove(VaultVoiceClip clip) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('删除这段录音？', 'Delete this recording?')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('取消', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('删除录音', 'Delete recording')),
          ),
        ],
      ),
    );
    if (!mounted || ok != true || !widget.draft.vault.unlocked) return;
    final d = widget.draft;
    d.change(
      d.value.copyWith(
        voiceClips: d.value.voiceClips.where((c) => c.id != clip.id).toList(),
      ),
    );
    if (selected == clip.id) setState(() => transcript = null);
  }

  Future<void> _append() async {
    final words = transcript;
    final d = widget.draft;
    if (words == null || d.value.deletedAt != null) return;
    try {
      await d.finish();
    } catch (_) {
      return;
    }
    if (!mounted || !d.vault.unlocked) return;
    final body = d.value.body;
    d.change(d.value.copyWith(body: body.isEmpty ? words : '$body\n$words'));
    setState(() => transcript = null);
    updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final note = widget.draft.value;
    final editable = note.deletedAt == null;
    final clips = note.voiceClips;
    final hasRoom =
        clips.length < VaultNote.maxVoiceClips && _available >= 64 * 1024;
    if (isWindowsDesktop) {
      if (clips.isEmpty) return const SizedBox.shrink();
      return Text(
        tr(
          '已保存 ${clips.length} 段录音，可在 iPhone、Mac 或 Android 播放。',
          '${englishCount(clips.length, 'recording')} saved. Play on iPhone, Mac or Android.',
        ),
      );
    }
    if (!editable && clips.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < clips.length; i++)
          Row(
            key: ValueKey('voice-${clips[i].id}'),
            children: [
              IconButton(
                tooltip: action == _VoiceAction.play && selected == clips[i].id
                    ? tr('停止播放', 'Stop playback')
                    : tr('播放录音', 'Play recording'),
                onPressed: action == null
                    ? () => _begin(_VoiceAction.play, clips[i])
                    : action == _VoiceAction.play && selected == clips[i].id
                    ? finishForDeparture
                    : null,
                icon: Icon(
                  action == _VoiceAction.play && selected == clips[i].id
                      ? Icons.stop_circle_outlined
                      : Icons.play_circle_outline,
                  color: leaf,
                ),
              ),
              Expanded(
                child: Text(
                  tr(
                    '录音 ${i + 1} · ${_time(clips[i].durationMs)}',
                    'Recording ${i + 1} · ${_time(clips[i].durationMs)}',
                  ),
                ),
              ),
              if (editable)
                PopupMenuButton<String>(
                  enabled: action == null,
                  tooltip: tr('录音操作', 'Recording options'),
                  onSelected: (s) {
                    if (s == 'transcribe') {
                      unawaited(_transcribe(clips[i]));
                    }
                    if (s == 'remove') _remove(clips[i]);
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'transcribe',
                      child: Text(
                        tr('在本机转为中文', 'Transcribe in English on this device'),
                      ),
                    ),
                    PopupMenuItem(
                      value: 'remove',
                      child: Text(tr('删除录音', 'Delete recording')),
                    ),
                  ],
                ),
            ],
          ),
        if (editable && action == _VoiceAction.record)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: finishForDeparture,
              icon: const Icon(Icons.stop_circle_outlined),
              label: Text(
                recording
                    ? tr(
                        '结束录音 · ${_time(elapsed.elapsedMilliseconds)}',
                        'Stop · ${_time(elapsed.elapsedMilliseconds)}',
                      )
                    : tr(
                        '正在请求麦克风 · 取消',
                        'Requesting microphone access · Cancel',
                      ),
              ),
            ),
          ),
        if (editable && action != _VoiceAction.record)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('note-record'),
              onPressed: action == null && hasRoom
                  ? () => _begin(_VoiceAction.record)
                  : null,
              icon: const Icon(Icons.mic_none, size: 19),
              label: Text(
                hasRoom
                    ? tr('录制语音', 'Record audio')
                    : tr('录音容量已满', 'Recording limit reached'),
              ),
            ),
          ),
        if (action == _VoiceAction.transcribe)
          Row(
            children: [
              const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 8),
              Expanded(child: Text(tr('正在本机转写…', 'Transcribing on device…'))),
              TextButton(
                onPressed: finishForDeparture,
                child: Text(tr('取消转写', 'Cancel transcription')),
              ),
            ],
          ),
        if (transcript != null && editable)
          Container(
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: canvas,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(transcript!),
                Wrap(
                  children: [
                    TextButton(
                      onPressed: _append,
                      child: Text(tr('加入正文', 'Add to note')),
                    ),
                    TextButton(
                      onPressed: () => setState(() => transcript = null),
                      child: Text(tr('关闭', 'Close')),
                    ),
                  ],
                ),
              ],
            ),
          ),
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    );
  }
}
