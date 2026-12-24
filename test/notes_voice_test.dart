import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/notes/notes_page.dart';
import 'package:keyfolio/vault/vault.dart';

class _VoiceVault extends VaultController {
  @override
  bool unlocked = true;
  @override
  final List<VaultNote> notes = [];
  @override
  Future<VaultNote> saveNote(VaultNote note, {VaultNote? baseline}) async {
    notes.removeWhere((x) => x.id == note.id);
    notes.add(note);
    notifyListeners();
    return note;
  }
}

void main() {
  const channel = MethodChannel('vault/voice');
  testWidgets('选定单段录音后播放或在本机转写，确认后加入正文并允许删除', (t) async {
    final v = _VoiceVault();
    final data = Uint8List.fromList([5, 7, 9]);
    final clip = VaultVoiceClip(
      id: 'sample',
      bytes: data,
      mimeType: 'audio/mp4',
      durationMs: 6400,
    );
    v.notes.add(
      VaultNote(
        id: 'note',
        title: '庆典',
        body: '演出',
        voiceClips: [clip],
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      ),
    );
    final calls = <String>[];
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'transcribe' || call.method == 'play') {
        expect((call.arguments as Map)['bytes'], orderedEquals(data));
      }
      return call.method == 'transcribe' ? '合成转写。' : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: VaultNotesPage(vault: v)),
      ),
    );
    await t.tap(find.text('庆典'));
    await t.pumpAndSettle();
    expect(calls, isEmpty);
    await t.ensureVisible(find.byTooltip('播放录音'));
    await t.tap(find.byTooltip('播放录音'));
    await t.pumpAndSettle();
    expect(calls, ['play']);
    await t.tap(find.byTooltip('录音操作'));
    await t.pumpAndSettle();
    await t.tap(find.text('在本机转为中文'));
    await t.pumpAndSettle();
    expect(calls, ['play', 'transcribe']);
    expect(v.notes.single.body, '演出');
    await t.ensureVisible(find.text('加入正文'));
    await t.tap(find.text('加入正文'));
    await t.pumpAndSettle();
    expect(v.notes.single.body, '演出\n合成转写。');
    await t.ensureVisible(find.byTooltip('录音操作'));
    await t.tap(find.byTooltip('录音操作'));
    await t.pumpAndSettle();
    await t.tap(find.text('删除录音'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, '删除录音'));
    await t.pumpAndSettle();
    expect(v.notes.single.voiceClips, isEmpty);
  });

  testWidgets('明确开始录音，离开时先停止并将返回的 AAC 内容加入加密草稿', (t) async {
    final v = _VoiceVault();
    final result = Completer<Map<String, dynamic>>();
    final messenger = t.binding.defaultBinaryMessenger;
    final calls = <String>[];
    String? token;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'record') {
        token = (call.arguments as Map)['token'];
        return await result.future;
      }
      if (call.method == 'stopRecording') {
        expect((call.arguments as Map)['token'], token);
        result.complete({
          'bytes': Uint8List.fromList([1, 2]),
          'durationMs': 1250,
        });
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: VaultNotesPage(vault: v)),
      ),
    );
    await t.tap(find.byKey(const ValueKey('note-new')));
    await t.pumpAndSettle();
    final record = find.byKey(const ValueKey('note-record'));
    await t.ensureVisible(record);
    await t.tap(record);
    await t.pump();
    expect(calls, ['record']);
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(
        MethodCall('recordingStarted', {'token': token}),
      ),
      null,
    );
    await t.pump();
    expect(find.textContaining('结束录音'), findsOneWidget);
    await flushPendingNotes(v);
    await t.pump();
    expect(calls, ['record', 'stopRecording']);
    final saved = v.notes.single.voiceClips.single;
    expect(saved.mimeType, 'audio/mp4');
    expect(saved.bytes, orderedEquals([1, 2]));
    expect(saved.durationMs, 1250);
  });
}
