import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/notes/notes_page.dart';
import 'package:keyfolio/ui/style.dart';
import 'package:keyfolio/ui/vault_resume_location.dart';
import 'package:keyfolio/vault/vault.dart';

class _Vault extends VaultController {
  @override
  bool unlocked = true;
  @override
  bool includeLockedNotesInSearch = false;
  @override
  final noteFolders = [const VaultNoteFolder(id: 'folder', name: 'Home')];
  @override
  final notes = [
    VaultNote(
      id: 'id',
      title: 'Private subject',
      body: 'Hidden details',
      checklist: const [VaultChecklistItem(id: 'item', text: 'Code word')],
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
      folderId: 'folder',
    ),
  ];
  final locks = <String, String>{};
  Completer<bool>? pending;
  final checked = <String>[];

  void publish() => notifyListeners();

  @override
  String? noteLock(String id) => locks[id];

  @override
  Future<bool> verifyNotePassword(String id, String password) async {
    checked.add(id);
    if (pending != null) return pending!.future;
    return locks[id] == password;
  }

  @override
  Future<void> setNotePassword(
    String id,
    String? newPassword, {
    String? currentPassword,
  }) async {
    if (currentPassword != locks[id]) {
      throw const VaultException('Wrong current password');
    }
    if (newPassword == null) {
      locks.remove(id);
    } else {
      locks[id] = newPassword;
    }
    publish();
  }

  @override
  Future<VaultNote> saveNote(VaultNote note, {VaultNote? baseline}) async {
    notes.removeWhere((n) => n.id == note.id);
    notes.add(note);
    publish();
    return note;
  }

  @override
  Future<void> deleteNote(String id) async {
    notes[0] = notes.first.copyWith(deletedAt: DateTime.now());
    publish();
  }

  @override
  Future<void> purgeNote(String id) async {
    notes.removeWhere((n) => n.id == id);
    publish();
  }
}

Finder _key(String id) => find.byKey(ValueKey(id));
Finder _body() =>
    find.descendant(of: _key('note-body'), matching: find.byType(TextField));

Future<void> _show(
  WidgetTester t,
  _Vault vault, {
  bool wide = false,
  VaultResumeLocation? saved,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = Size(wide ? 1100 : 390, 844);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(vault.dispose);
  await t.pumpWidget(
    MaterialApp(
      theme: vaultTheme(),
      home: Scaffold(
        body: VaultNotesPage(vault: vault, resumeLocation: saved),
      ),
    ),
  );
  await t.pumpAndSettle();
}

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.tap(f);
  await t.pumpAndSettle();
}

Future<void> _submit(WidgetTester t, {String? current, String? next}) async {
  if (current != null) {
    expect(
      t.widget<TextField>(_key('note-password-current')).obscureText,
      isTrue,
    );
    await t.enterText(_key('note-password-current'), current);
  }
  if (next != null) {
    await t.enterText(_key('note-password-new'), next);
    await t.enterText(_key('note-password-confirm'), next);
  }
  await _tap(t, _key('note-password-submit'));
}

void _redacted() {
  for (final content in ['Private subject', 'Hidden details', 'Code word']) {
    expect(find.textContaining(content, skipOffstage: false), findsNothing);
  }
  expect(_body(), findsNothing);
}

Future<void> _swipe(WidgetTester t) async {
  await t.drag(_key('note-row-id'), const Offset(-340, 0));
  await t.pumpAndSettle();
}

Future<void> _folder(WidgetTester t, String name) async {
  await _tap(t, find.byTooltip('选择备忘录文件夹'));
  await _tap(t, find.text(name).last);
}

void main() {
  testWidgets('菜单未开启保险箱自动锁定时，进入后台也会单独重锁备忘录并保存输入', (t) async {
    final v = _Vault();
    v.locks['id'] = 'p';
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _show(t, v);
    await _tap(t, _key('note-row-id'));
    await _submit(t, current: 'p');
    await t.enterText(_body(), 'Just typed');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await t.pump();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(v.unlocked, isTrue);
    expect(v.notes.single.body, 'Just typed');
    expect(find.text('Just typed', skipOffstage: false), findsNothing);
    _redacted();
    await _tap(t, _key('note-row-id'));
    expect(find.text('解锁备忘录'), findsOneWidget);
    await _tap(t, find.text('取消'));
  });

  testWidgets('远端加锁隐藏当前编辑器并提交已接受的草稿，未验证前不能重开', (t) async {
    final v = _Vault();
    await _show(t, v);
    await _tap(t, _key('note-row-id'));
    await t.enterText(_body(), 'Pending before sync');
    v.locks['folder'] = 'remote';
    v.publish();
    await t.pumpAndSettle();
    _redacted();
    expect(v.notes.single.body, 'Pending before sync');
    expect(
      find.textContaining('Pending before sync', skipOffstage: false),
      findsNothing,
    );
    await _tap(t, _key('note-row-id'));
    await _submit(t, current: 'remote');
    expect(
      t.widget<TextField>(_body()).controller!.text,
      'Pending before sync',
    );
  });

  testWidgets('单篇和文件夹锁分开验证，搜索可匹配但不显示受保护内容，退后台保存并重新上锁', (t) async {
    final v = _Vault();
    v.locks.addAll({'folder': 'parent', 'id': 'child'});
    final saved = VaultResumeLocation()
      ..noteId = 'id'
      ..noteScope = VaultNoteScope.folder
      ..noteFolderId = 'folder';
    await _show(t, v, saved: saved);
    _redacted();
    expect(find.text('已锁定的备忘录'), findsOneWidget);
    final search = find.widgetWithText(TextField, '搜索备忘录');
    await t.enterText(search, 'code');
    await t.pumpAndSettle();
    expect(_key('note-row-id'), findsNothing);
    v.includeLockedNotesInSearch = true;
    v.publish();
    await t.pumpAndSettle();
    _redacted();
    await _tap(t, _key('note-row-id'));
    expect(find.text('解锁文件夹'), findsOneWidget);
    await _submit(t, current: 'child');
    expect(find.text('密码不正确，请重试。'), findsOneWidget);
    await _submit(t, current: 'parent');
    expect(find.text('解锁备忘录'), findsOneWidget);
    _redacted();
    await _submit(t, current: 'child');
    expect(v.checked, ['folder', 'folder', 'id']);
    expect(t.widget<TextField>(_body()).controller!.text, 'Hidden details');
    await t.enterText(_body(), 'Immediate draft');
    relockProtectedNotes(v);
    await t.pumpAndSettle();
    _redacted();
    expect(v.notes.single.body, 'Immediate draft');
    expect(find.text('Immediate draft', skipOffstage: false), findsNothing);
    await _tap(t, _key('note-row-id'));
    expect(find.text('解锁文件夹'), findsOneWidget);
    await _tap(t, find.text('取消'));
  });

  testWidgets('取消或后台时撤销密码弹窗和迟到的验证，远程更改密码后重新上锁', (t) async {
    final v = _Vault();
    v.locks['id'] = 'one';
    v.pending = Completer<bool>();
    await _show(t, v, wide: true);
    await _tap(t, _key('note-row-id'));
    await _submit(t, current: 'one');
    relockProtectedNotes(v);
    await t.pumpAndSettle();
    v.pending!.complete(true);
    v.pending = null;
    await t.pumpAndSettle();
    _redacted();
    expect(_key('note-password-current'), findsNothing);
    await _tap(t, _key('note-row-id'));
    await _submit(t, current: 'one');
    expect(_body(), findsOneWidget);
    v.locks['id'] = 'two';
    v.publish();
    await t.pumpAndSettle();
    _redacted();
    await _tap(t, _key('note-row-id'));
    await _submit(t, current: 'two');
    expect(_body(), findsOneWidget);
    v.unlocked = false;
    v.publish();
    await t.pumpAndSettle();
    v.unlocked = true;
    v.publish();
    await t.pumpAndSettle();
    _redacted();
  });

  testWidgets('单篇独立密码可设置、更改和移除，更改需提供正确旧密码', (t) async {
    final v = _Vault();
    await _show(t, v);
    await _tap(t, _key('note-row-id'));
    await _tap(t, find.byTooltip('备忘录操作'));
    await _tap(t, _key('note-password'));
    await _submit(t, next: 'first');
    _redacted();
    expect(v.locks, {'id': 'first'});
    await _tap(t, _key('note-row-id'));
    await _submit(t, current: 'first');
    await _tap(t, find.byTooltip('备忘录操作'));
    await _tap(t, find.text('修改备忘录密码'));
    await _submit(t, current: 'wrong', next: 'next');
    expect(find.text('Wrong current password'), findsOneWidget);
    expect(v.locks['id'], 'first');
    await _submit(t, current: 'first', next: 'next');
    _redacted();
    await _tap(t, _key('note-row-id'));
    await _submit(t, current: 'next');
    await _tap(t, find.byTooltip('备忘录操作'));
    await _tap(t, find.text('移除备忘录密码'));
    await _submit(t, current: 'next');
    expect(v.locks, isEmpty);
  });

  testWidgets('加锁文件夹需要先解锁，移动到受保护文件夹前要求密码', (t) async {
    final v = _Vault();
    v.notes[0] = v.notes[0].copyWith(clearFolder: true);
    await _show(t, v);
    await _folder(t, 'Home');
    await _tap(t, find.byTooltip('文件夹操作'));
    await _tap(t, _key('folder-password'));
    await _submit(t, next: 'folder-pass');
    expect(v.locks, {'folder': 'folder-pass'});
    await _tap(t, _key('note-row-id'));
    await _tap(t, find.byTooltip('备忘录操作'));
    await _tap(t, find.text('移动到文件夹'));
    await _tap(t, find.text('Home'));
    expect(find.text('解锁文件夹'), findsOneWidget);
    await _tap(t, find.text('取消'));
    expect(v.notes.single.folderId, isNull);
    await _tap(t, find.byTooltip('备忘录操作'));
    await _tap(t, find.text('移动到文件夹'));
    await _tap(t, find.text('Home'));
    await _submit(t, current: 'folder-pass');
    expect(v.notes.single.folderId, 'folder');
    await _tap(t, find.byTooltip('返回备忘录列表'));
    _redacted();
    await _folder(t, 'Home');
    await _submit(t, current: 'folder-pass');
    expect(find.text('Private subject'), findsOneWidget);
    await _tap(t, find.byTooltip('文件夹操作'));
    await _tap(t, find.text('锁定文件夹'));
    _redacted();
  });

  testWidgets('左滑移到最近删除，移除加锁备忘录时验证，永久删除仍要确认', (t) async {
    final v = _Vault();
    v.locks['id'] = 'p';
    await _show(t, v);
    await _swipe(t);
    await _tap(t, find.text('取消'));
    expect(v.notes.single.deletedAt, isNull);
    await _swipe(t);
    await _submit(t, current: 'p');
    expect(v.notes.single.deletedAt, isNotNull);
    await _folder(t, '最近删除');
    _redacted();
    await _swipe(t);
    await _submit(t, current: 'p');
    expect(find.text('永久删除这篇备忘录？'), findsOneWidget);
    await _tap(t, find.text('取消'));
    expect(v.notes, hasLength(1));
    await _swipe(t);
    await _submit(t, current: 'p');
    await _tap(t, find.text('永久删除'));
    expect(v.notes, isEmpty);
  });
}
