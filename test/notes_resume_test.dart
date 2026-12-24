import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/notes/notes_page.dart';
import 'package:keyfolio/ui/vault_resume_location.dart';
import 'package:keyfolio/vault/vault.dart';

class _Vault extends VaultController {
  @override
  bool unlocked = true;
  final records = <VaultNote>[];
  final folders = <VaultNoteFolder>[];
  @override
  List<VaultNote> get notes {
    if (!unlocked) throw StateError('锁屏时不应读取备忘录');
    return records;
  }

  @override
  List<VaultNoteFolder> get noteFolders {
    if (!unlocked) throw StateError('锁屏时不应读取文件夹');
    return folders;
  }

  void open(bool value) {
    unlocked = value;
    notifyListeners();
  }
}

Finder _body() => find.descendant(
  of: find.byKey(const ValueKey('note-body')),
  matching: find.byType(TextField),
);
Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.tap(f);
  await t.pumpAndSettle();
}

void main() {
  testWidgets('手机锁定隐藏正文、文件夹与搜索，解锁在原文件夹重新读取选中的备忘录', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 844);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final v = _Vault()
      ..folders.add(const VaultNoteFolder(id: 'folder-id', name: '私密目录'));
    final date = DateTime(2026);
    v.records.add(
      VaultNote(
        id: 'note-id',
        folderId: 'folder-id',
        title: '私密标题',
        body: '旧正文 · 搜索用词',
        createdAt: date,
        updatedAt: date,
      ),
    );
    final position = VaultResumeLocation();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VaultNotesPage(vault: v, resumeLocation: position),
        ),
      ),
    );
    await _tap(t, find.byTooltip('选择备忘录文件夹'));
    await _tap(t, find.text('私密目录'));
    await t.enterText(find.widgetWithText(TextField, '搜索备忘录'), '搜索用词');
    await t.pump();
    await _tap(t, find.byKey(const ValueKey('note-row-note-id')));
    expect(t.widget<TextField>(_body()).controller!.text, '旧正文 · 搜索用词');
    expect(position.noteScope, VaultNoteScope.folder);
    expect(position.noteFolderId, 'folder-id');
    expect(position.noteId, 'note-id');
    v.open(false);
    await t.pump();
    for (final word in ['私密目录', '私密标题', '旧正文 · 搜索用词', '搜索用词']) {
      expect(find.text(word, skipOffstage: false), findsNothing);
    }
    expect(find.byType(TextField, skipOffstage: false), findsNothing);
    v.records[0] = v.records.single.copyWith(body: '解锁时的新正文');
    v.open(true);
    await t.pumpAndSettle();
    expect(t.widget<TextField>(_body()).controller!.text, '解锁时的新正文');
    expect(find.text('私密目录'), findsOneWidget);
    await _tap(t, find.byTooltip('返回备忘录列表'));
    expect(position.noteId, isNull);
    expect(find.text('私密目录'), findsOneWidget);
    expect(
      t
          .widget<TextField>(find.widgetWithText(TextField, '搜索备忘录'))
          .controller!
          .text,
      isEmpty,
    );
  });

  testWidgets('桌面编辑器销毁并重建后回到原记录与滚动位置', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1000, 750);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final v = _Vault();
    final now = DateTime.now();
    v.records.add(
      VaultNote(
        id: 'long',
        title: '长备忘录',
        body: List.generate(100, (i) => '第 $i 段文字').join('\n'),
        createdAt: now,
        updatedAt: now,
      ),
    );
    final position = VaultResumeLocation();
    Widget page() => MaterialApp(
      home: Scaffold(
        body: VaultNotesPage(vault: v, resumeLocation: position),
      ),
    );
    await t.pumpWidget(page());
    await _tap(t, find.byKey(const ValueKey('note-row-long')));
    ScrollController editorScroll() => t
        .widget<ListView>(
          find.ancestor(of: _body(), matching: find.byType(ListView)),
        )
        .controller!;
    editorScroll().jumpTo(180);
    await t.pump();
    expect(position.noteEditorOffset, 180);
    v.open(false);
    await t.pump();
    await t.pumpWidget(const SizedBox.shrink());
    expect(position.noteId, 'long');
    expect(position.noteEditorOffset, 180);
    v.open(true);
    await t.pumpWidget(page());
    await t.pumpAndSettle();
    expect(editorScroll().offset, closeTo(180, 1));
    expect(find.byKey(const ValueKey('note-row-long')), findsOneWidget);
  });

  testWidgets('空白新备忘录重建为空编辑器，已永久删除的旧备忘录回到列表', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 844);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final v = _Vault();
    final position = VaultResumeLocation();
    Widget page() => MaterialApp(
      home: Scaffold(
        body: VaultNotesPage(vault: v, resumeLocation: position),
      ),
    );
    await t.pumpWidget(page());
    await _tap(t, find.byKey(const ValueKey('note-new')));
    final id = position.noteId;
    expect(id, isNotNull);
    expect(position.newNote, isTrue);
    v.open(false);
    await t.pumpWidget(const SizedBox.shrink());
    v.open(true);
    await t.pumpWidget(page());
    await t.pumpAndSettle();
    expect(position.noteId, id);
    expect(_body(), findsOneWidget);
    expect(v.notes, isEmpty);
    v.open(false);
    await t.pump();
    position.newNote =
        false; // A previously saved record was purged on another device.
    v.open(true);
    await t.pumpAndSettle();
    expect(_body(), findsNothing);
    expect(position.noteId, isNull);
    expect(find.text('还没有备忘录'), findsOneWidget);
    position
      ..page = 3
      ..platformId = 'p'
      ..selectedAccount = 'a'
      ..editorPlatformId = 'p'
      ..editingAccountId = 'a'
      ..editing = true
      ..noteScope = VaultNoteScope.trash
      ..noteId = 'n'
      ..noteFolderId = 'f'
      ..newNote = true
      ..noteEditorOffset = 300
      ..noteListOffset = 100;
    position.clear();
    expect(position.page, 0);
    expect(position.editing, isFalse);
    expect([
      position.platformId,
      position.selectedAccount,
      position.editorPlatformId,
      position.editingAccountId,
      position.noteId,
      position.noteFolderId,
    ], everyElement(isNull));
    expect(position.noteScope, VaultNoteScope.all);
    expect(position.newNote, isFalse);
    expect(position.noteEditorOffset, 0);
    expect(position.noteListOffset, 0);
  });
}
