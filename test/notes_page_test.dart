import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/notes/notes_page.dart';
import 'package:keyfolio/ui/style.dart';
import 'package:keyfolio/vault/vault.dart';

import 'search_keyboard.dart';

class _Vault extends VaultController {
  @override
  bool unlocked = true;
  @override
  final List<VaultNote> notes = [];
  @override
  final List<VaultNoteFolder> noteFolders = [];
  int saveCalls = 0;
  bool fail = false;
  Completer<void>? hold;
  String? conflictId;
  final baselines = <VaultNote?>[];

  @override
  Future<VaultNote> saveNote(VaultNote note, {VaultNote? baseline}) async {
    saveCalls++;
    baselines.add(baseline);
    final wait = hold;
    hold = null;
    if (wait != null) await wait.future;
    if (fail) throw const VaultException('磁盘空间不足');
    final id = conflictId;
    conflictId = null;
    if (id != null) note = note.copyWith(id: id, title: '${note.title}（冲突副本）');
    _put(note);
    return note;
  }

  void publish() => notifyListeners();

  void _put(VaultNote note) {
    notes.removeWhere((n) => n.id == note.id);
    notes.add(note);
    publish();
  }

  @override
  Future<void> deleteNote(String id) async => _put(
    notes.firstWhere((n) => n.id == id).copyWith(deletedAt: DateTime.now()),
  );
  @override
  Future<void> restoreNote(String id) async =>
      _put(notes.firstWhere((n) => n.id == id).copyWith(clearDeletedAt: true));
  @override
  Future<void> purgeNote(String id) async {
    notes.removeWhere((n) => n.id == id);
    publish();
  }

  @override
  Future<void> saveNoteFolder(VaultNoteFolder folder) async {
    noteFolders.removeWhere((f) => f.id == folder.id);
    noteFolders.add(folder);
    publish();
  }

  @override
  Future<void> deleteNoteFolder(String id) async {
    noteFolders.removeWhere((f) => f.id == id);
    for (var i = 0; i < notes.length; i++) {
      if (notes[i].folderId == id) {
        notes[i] = notes[i].copyWith(clearFolder: true);
      }
    }
    publish();
  }
}

Finder keyed(String id) => find.byKey(ValueKey(id));
Finder input(String id) =>
    find.descendant(of: keyed(id), matching: find.byType(TextField));

Future<void> _start(WidgetTester tester, _Vault v, {bool wide = false}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(wide ? 1000 : 390, 844);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: vaultTheme(),
      home: Scaffold(body: VaultNotesPage(vault: v)),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> click(WidgetTester t, Finder finder) async {
  await t.ensureVisible(finder);
  await t.tap(finder);
  await t.pumpAndSettle();
}

Future<void> chooseScope(WidgetTester t, String label) async {
  await click(t, find.byTooltip('选择备忘录文件夹'));
  await click(t, find.text(label).last);
}

void main() {
  testWidgets('iPhone 备忘录搜索时点空白收起键盘，再次搜索后可直接点开备忘录', (t) async {
    final v = _Vault();
    final now = DateTime(2026);
    for (final title in ['会议记录', '采购清单']) {
      v.notes.add(
        VaultNote(id: title, title: title, createdAt: now, updatedAt: now),
      );
    }
    await _start(t, v);
    await dismissSearchKeyboardAndRefocus(
      t,
      find.widgetWithText(TextField, '搜索备忘录'),
      '会议',
    );
    expect(keyed('note-row-采购清单'), findsNothing);
    await click(t, keyed('note-row-会议记录'));
    expect(t.widget<TextField>(input('note-title')).controller!.text, '会议记录');
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iPhone 左缘右滑先保存草稿，保存成功才回到原文件夹', (t) async {
    final v = _Vault()
      ..noteFolders.add(const VaultNoteFolder(id: 'books', name: '藏书'));
    await _start(t, v);
    await chooseScope(t, '藏书');
    await click(t, keyed('note-new'));
    await t.enterText(input('note-body'), '新书清单');

    Future<void> swipeBack() async {
      await t.timedDragFrom(
        const Offset(3, 310),
        const Offset(280, 0),
        const Duration(milliseconds: 180),
      );
      await t.pumpAndSettle();
    }

    v.fail = true;
    await swipeBack();
    expect(input('note-body'), findsOneWidget);
    expect(find.textContaining('磁盘空间不足'), findsOneWidget);
    expect(v.notes, isEmpty);

    v.fail = false;
    await swipeBack();
    expect(input('note-body'), findsNothing);
    expect(find.text('藏书'), findsOneWidget);
    expect(keyed('note-row-${v.notes.single.id}'), findsOneWidget);
    expect(v.notes.single.folderId, 'books');
    expect(v.notes.single.body, '新书清单');
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('手机新建文件夹与备忘录，自动保存清单、置顶、移动和搜索', (t) async {
    final v = _Vault();
    await _start(t, v);
    await click(t, find.byTooltip('新建文件夹'));
    await t.enterText(find.byType(TextFormField), '器材');
    await t.pump();
    await click(t, find.text('保存'));
    expect(find.text('器材'), findsOneWidget);
    await click(t, keyed('note-new'));
    await t.enterText(input('note-title'), '麦克风');
    await t.enterText(input('note-body'), '会议室收纳柜');
    await click(t, keyed('note-add-check'));
    final id = v.notes.single.checklist.single.id;
    await t.enterText(input('note-check-$id'), '更换电池');
    await click(t, find.byType(Checkbox));
    await click(t, find.byTooltip('置顶备忘录'));
    expect(v.notes.single.title, '麦克风');
    expect(v.notes.single.body, '会议室收纳柜');
    expect(v.notes.single.checklist.single.text, '更换电池');
    expect(v.notes.single.checklist.single.checked, isTrue);
    expect(v.notes.single.pinned, isTrue);
    expect(v.notes.single.folderId, v.noteFolders.single.id);

    await click(t, find.byTooltip('备忘录操作'));
    await click(t, find.text('移动到文件夹'));
    await click(t, find.text('未归档'));
    expect(v.notes.single.folderId, isNull);
    await click(t, find.byTooltip('返回备忘录列表'));
    expect(find.text('未归档'), findsOneWidget);
    await chooseScope(t, '全部备忘录');
    final search = find.widgetWithText(TextField, '搜索备忘录');
    await t.enterText(search, '更换电池');
    await t.pump();
    expect(find.text('麦克风'), findsOneWidget);
    expect(find.textContaining('会议室收纳柜'), findsOneWidget);
    await t.enterText(search, '不存在');
    await t.pump();
    expect(find.text('没有匹配的备忘录'), findsOneWidget);
  });

  testWidgets('最近删除只读，恢复保留原目录，永久删除需要确认', (t) async {
    final v = _Vault();
    v.noteFolders.add(const VaultNoteFolder(id: 'books', name: '藏书'));
    final now = DateTime(2020, 1, 1);
    v.notes.add(
      VaultNote(
        id: 'one',
        title: '目录',
        body: '合成正文',
        folderId: 'books',
        createdAt: now,
        updatedAt: now,
      ),
    );
    await _start(t, v);
    Future<void> trash() async {
      await click(t, keyed('note-row-one'));
      await click(t, find.byTooltip('备忘录操作'));
      await click(t, find.text('移到最近删除'));
      expect(v.notes.single.deletedAt, isNotNull);
      await chooseScope(t, '最近删除');
      await click(t, keyed('note-row-one'));
      expect(t.widget<TextField>(input('note-body')).readOnly, isTrue);
      expect(keyed('note-add-check'), findsNothing);
    }

    await trash();
    await click(t, find.text('恢复备忘录'));
    expect(v.notes.single.deletedAt, isNull);
    expect(v.notes.single.folderId, 'books');
    expect(find.text('最近删除为空'), findsOneWidget);
    await chooseScope(t, '藏书');
    await trash();
    await click(t, find.byTooltip('永久删除备忘录'));
    await click(t, find.text('取消'));
    expect(v.notes, isNotEmpty);
    await click(t, find.byTooltip('永久删除备忘录'));
    await click(t, find.text('永久删除'));
    expect(v.notes, isEmpty);
  });

  testWidgets('桌面双栏保留中文输入法候选、光标，仅保存上屏后的输入', (t) async {
    final v = _Vault();
    await _start(t, v, wide: true);
    await click(t, keyed('note-new'));
    expect(find.widgetWithText(TextField, '搜索备忘录'), findsOneWidget);
    final field = input('note-title');
    await t.showKeyboard(field);
    final controller = t.widget<TextField>(field).controller!;
    const composing = TextEditingValue(
      text: 'zhong',
      selection: TextSelection.collapsed(offset: 5),
      composing: TextRange(start: 0, end: 5),
    );
    t.testTextInput.updateEditingValue(composing);
    await t.pump(const Duration(milliseconds: 700));
    expect(v.saveCalls, 0);
    v.publish();
    await t.pump();
    expect(t.widget<TextField>(field).controller, same(controller));
    expect(controller.value, composing);
    t.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '中',
        selection: TextSelection.collapsed(offset: 1),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(v.saveCalls, 0);
    t.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '中文',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(v.saveCalls, 1);
    expect(v.notes.single.title, '中文');
    expect(controller.selection.extentOffset, 2);
    expect(
      find.byKey(ValueKey('note-row-${v.notes.single.id}')),
      findsOneWidget,
    );
  });

  testWidgets('桌面快捷键新建与搜索，无标题时使用正文首行，置顶优先', (t) async {
    final v = _Vault();
    final old = DateTime(2020);
    final now = DateTime.now();
    v.notes.addAll([
      VaultNote(id: 'newer', title: '新内容', createdAt: now, updatedAt: now),
      VaultNote(
        id: 'pinned',
        body: '\n首行标题\n预览段落',
        pinned: true,
        createdAt: old,
        updatedAt: old,
      ),
    ]);
    await _start(t, v, wide: true);
    expect(
      t.getTopLeft(keyed('note-row-pinned')).dy,
      lessThan(t.getTopLeft(keyed('note-row-newer')).dy),
    );
    expect(find.text('首行标题'), findsOneWidget);
    expect(find.textContaining('预览段落'), findsOneWidget);
    Future<void> shortcut(LogicalKeyboardKey key) async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await t.sendKeyEvent(key);
      await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await t.pumpAndSettle();
    }

    await shortcut(LogicalKeyboardKey.keyN);
    expect(
      t.widget<TextField>(input('note-title')).focusNode!.hasFocus,
      isTrue,
    );
    await shortcut(LogicalKeyboardKey.keyF);
    final search = find.widgetWithText(TextField, '搜索备忘录');
    expect(t.widget<TextField>(search).focusNode!.hasFocus, isTrue);
  });

  testWidgets('保存失败留在编辑器，卸载页面后可以重试并完成刷新', (t) async {
    final v = _Vault()..fail = true;
    await _start(t, v);
    await click(t, keyed('note-new'));
    await t.enterText(input('note-body'), '在断盘期间编辑');
    await t.pump(const Duration(milliseconds: 401));
    await t.pump();
    expect(find.textContaining('磁盘空间不足'), findsOneWidget);
    await click(t, find.byTooltip('返回备忘录列表'));
    expect(input('note-body'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await expectLater(flushPendingNotes(v), throwsA(isA<VaultException>()));
    v.fail = false;
    await flushPendingNotes(v);
    expect(v.notes.single.body, '在断盘期间编辑');
  });

  testWidgets('显式刷新完成候选，冲突副本接收后续编辑；强制锁定取消迟到的写入', (t) async {
    final v = _Vault();
    await _start(t, v);
    await click(t, keyed('note-new'));
    await t.showKeyboard(input('note-title'));
    t.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '拼yin',
        selection: TextSelection.collapsed(offset: 4),
        composing: TextRange(start: 1, end: 4),
      ),
    );
    await t.pump();
    await flushPendingNotes(v);
    expect(v.notes.single.title, '拼yin');
    await t.enterText(input('note-title'), '标题');
    v.conflictId = 'copy';
    final held = Completer<void>();
    v.hold = held;
    final flushing = flushPendingNotes(v);
    await t.enterText(input('note-body'), '继续写');
    held.complete();
    await flushing;
    await t.pump();
    expect(v.notes.last.id, 'copy');
    expect(v.notes.last.body, '继续写');
    expect(v.notes.last.title, '标题（冲突副本）');
    expect(v.baselines.last!.id, 'copy');

    final late = Completer<void>();
    v.hold = late;
    await t.enterText(input('note-body'), '正在落盘');
    await t.pump(const Duration(milliseconds: 400));
    final calls = v.saveCalls;
    await t.enterText(input('note-body'), '无权限保留的后续编辑');
    discardPendingNotes(v);
    v.unlocked = false;
    v.publish();
    await t.pump();
    v.unlocked = true;
    v.publish();
    await t.pump();
    late.complete();
    await t.pumpAndSettle();
    await flushPendingNotes(v);
    expect(v.saveCalls, calls);
    expect(v.notes.last.body, isNot('无权限保留的后续编辑'));
  });
}
