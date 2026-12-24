import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/accounts/account_editor.dart';
import 'package:keyfolio/ui/style.dart';
import 'package:keyfolio/vault/vault.dart';

const _platform = VaultPlatform(id: 'site', name: '示例平台');
const _googleA = VaultAccount(
  id: 'google-a',
  platform: 'Google',
  platformId: 'google',
  label: 'A',
  username: 'first@example.test',
);
const _googleB = VaultAccount(
  id: 'google-b',
  platform: 'Google',
  platformId: 'google',
  label: 'B',
  username: 'second@example.test',
  password: 'test-only-provider-password',
  notes: 'test-only-provider-notes',
);

void main() {
  final picker = find.byKey(const ValueKey('account-login-picker'));
  final search = find.byKey(const ValueKey('account-login-search'));
  final save = find.byKey(const ValueKey('account-save'));
  final first = find.text('A · first@example.test');
  final second = find.text('B · second@example.test');

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('新账户可按平台、别名和用户名选择登录账户，恢复草稿后仅保存关联', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 568));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final resume = AccountEditorResume();
    VaultAccount? saved;
    Widget editor([VaultEditorDraft? restored]) => MaterialApp(
      theme: vaultTheme(),
      home: AccountEditor(
        platform: _platform,
        accounts: const [_googleA, _googleB],
        restored: restored,
        resume: resume,
        onSave: (a) async => saved = a,
        onClose: () {},
      ),
    );
    await tester.pumpWidget(editor());
    await tap(tester, find.text('关联登录账户'));
    expect(first, findsOneWidget);
    expect(second, findsOneWidget);
    for (final query in ['GoogLe B', 'SECOND@']) {
      await tester.enterText(search, query);
      await tester.pumpAndSettle();
      expect(first, findsNothing);
      expect(second, findsOneWidget);
    }
    await tester.enterText(search, 'test-only-provider');
    await tester.pumpAndSettle();
    expect(find.text('没有找到匹配的账户'), findsOneWidget);
    await tester.enterText(search, 'google');
    await tester.pumpAndSettle();
    await tap(tester, second);
    expect(find.text('使用 Google 登录'), findsOneWidget);
    final draft = resume.read!();
    expect(draft.account.loginAccountId, _googleB.id);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(editor(draft));
    expect(second, findsOneWidget);
    await tap(tester, save);
    expect(saved!.loginAccountId, _googleB.id);
    expect(saved!.username, isEmpty);
    expect(saved!.password, isEmpty);
    expect(saved!.notes, isEmpty);
  });

  testWidgets('没有其他平台的账户时给出操作提示，取消后仍可独立保存', (tester) async {
    VaultAccount? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: AccountEditor(
          platform: _platform,
          onSave: (a) async => saved = a,
          onClose: () {},
        ),
      ),
    );
    await tap(tester, picker);
    expect(find.textContaining('请先在其他平台添加账户'), findsOneWidget);
    await tap(tester, find.byTooltip('取消'));
    await tap(tester, save);
    expect(saved!.loginAccountId, isNull);
  });

  testWidgets('失效关联可更换和解除，不能关联同平台或循环账户，本地凭据保持独立', (tester) async {
    const account = VaultAccount(
      id: 'target',
      platformId: 'site',
      loginAccountId: 'missing',
      username: 'local-user',
      password: 'test-only-local-password',
    );
    final resume = AccountEditorResume();
    VaultAccount? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: AccountEditor(
          platform: _platform,
          account: account,
          resume: resume,
          accounts: const [
            account,
            VaultAccount(id: 'sibling', platformId: 'site', label: '同平台'),
            VaultAccount(
              id: 'dependent',
              platformId: 'other',
              label: '反向关联',
              loginAccountId: 'target',
            ),
            _googleA,
            _googleB,
          ],
          onSave: (a) async => saved = a,
          onClose: () {},
        ),
      ),
    );
    expect(find.text('关联的登录账户已失效'), findsOneWidget);
    await tap(tester, picker);
    expect(find.text('同平台'), findsNothing);
    expect(find.text('反向关联'), findsNothing);
    await tap(tester, first);
    await tap(tester, picker);
    await tap(tester, find.byTooltip('取消'));
    expect(first, findsOneWidget);
    await tap(tester, picker);
    await tap(tester, second);
    final changed = resume.read!().account;
    expect(changed.loginAccountId, _googleB.id);
    await tap(tester, find.byTooltip('解除关联'));
    expect(find.text('关联登录账户'), findsOneWidget);
    await tap(tester, save);
    expect(saved!.loginAccountId, isNull);
    for (final a in [changed, saved!]) {
      expect(a.username, account.username);
      expect(a.password, account.password);
    }
  });
}
