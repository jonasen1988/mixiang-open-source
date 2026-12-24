import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/ui/note_security_settings.dart';
import 'package:keyfolio/vault/vault.dart';

class _SettingsVault extends VaultController {
  @override
  bool unlocked = true;
  @override
  bool includeLockedNotesInSearch = false;
  int clears = 0;
  void check(String master) {
    if (master != 'test-master') throw const VaultException('当前主密码不正确。');
  }

  @override
  Future<void> clearNotePasswords(String masterPassword) async {
    check(masterPassword);
    clears++;
    notifyListeners();
  }

  @override
  Future<void> setIncludeLockedNotesInSearch(
    bool value,
    String masterPassword,
  ) async {
    check(masterPassword);
    includeLockedNotesInSearch = value;
    notifyListeners();
  }
}

void main() {
  testWidgets('每次修改搜索与清除全部密码都要单独验证当前主密码', (t) async {
    final v = _SettingsVault();
    addTearDown(v.dispose);
    int changed = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NoteSecuritySettings(vault: v, onChanged: () => changed++),
        ),
      ),
    );
    final search = find.byKey(const ValueKey('search-locked-notes'));
    final password = find.byKey(const ValueKey('note-security-master'));
    Future<void> tap(Finder item) async {
      await t.ensureVisible(item);
      await t.tap(item);
      await t.pumpAndSettle();
    }

    Future<void> confirm(String value) async {
      expect(t.widget<TextField>(password).obscureText, isTrue);
      await t.enterText(password, value);
      await tap(find.byKey(const ValueKey('confirm-note-security')));
    }

    expect(find.text('搜索加锁的备忘录'), findsOneWidget);
    await tap(search);
    await confirm('note-password');
    expect(v.includeLockedNotesInSearch, isFalse);
    expect(changed, 0);
    await confirm('test-master');
    expect(v.includeLockedNotesInSearch, isTrue);
    expect(changed, 1);
    await tap(search);
    expect(t.widget<TextField>(password).controller!.text, isEmpty);
    await confirm('test-master');
    expect(v.includeLockedNotesInSearch, isFalse);
    await tap(find.byKey(const ValueKey('remove-note-passwords')));
    await confirm('wrong');
    expect(v.clears, 0);
    await confirm('test-master');
    expect(v.clears, 1);
    expect(changed, 3);
  });
}
