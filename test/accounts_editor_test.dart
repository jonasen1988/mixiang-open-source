import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/accounts/account_details.dart';
import 'package:keyfolio/accounts/account_editor.dart';
import 'package:keyfolio/accounts/reminders.dart';
import 'package:keyfolio/accounts/totp.dart';
import 'package:keyfolio/ui/style.dart';
import 'package:keyfolio/vault/vault.dart';

const platform = VaultPlatform(id: 'p', name: '测试平台');

void main() {
  final apple = TargetPlatformVariant({
    TargetPlatform.iOS,
    TargetPlatform.macOS,
  });

  testWidgets('Mac 别名保留整段拼音，并只保存选中的中文', (tester) async {
    expect(tester.binding.semanticsEnabled, isTrue);
    VaultAccount? saved;
    late StateSetter refreshEditor;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            refreshEditor = setState;
            return AccountEditor(
              platform: platform,
              onSave: (account) async {
                saved = account;
              },
              onClose: () {},
            );
          },
        ),
      ),
    );
    final alias = find.byKey(const ValueKey('account-label'));
    await tester.enterText(
      find.byKey(const ValueKey('account-password')),
      'ABC',
    );
    await tester.showKeyboard(alias);
    final controller = tester.widget<TextFormField>(alias).controller!;
    for (final syllables in ['w', 'wo', 'wod', 'wode']) {
      final composing = TextEditingValue(
        text: syllables,
        selection: TextSelection.collapsed(offset: syllables.length),
        composing: TextRange(start: 0, end: syllables.length),
      );
      tester.testTextInput.updateEditingValue(composing);
      refreshEditor(() {});
      await tester.pump();
      expect(controller.value, composing);
    }
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '我的',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('account-save')));
    await tester.pump();
    expect(saved?.label, '我的');
    expect(saved?.password, 'ABC');
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('Mac 输入法拒绝中文候选后还能继续输入英文密码', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AccountEditor(
          platform: platform,
          onSave: (_) async {},
          onClose: () {},
        ),
      ),
    );
    final password = find.byKey(const ValueKey('account-password'));
    await tester.enterText(password, 'ABC');
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'ABCni',
        selection: TextSelection.collapsed(offset: 5),
        composing: TextRange(start: 3, end: 5),
      ),
    );
    await tester.pump();
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'ABC你',
        selection: TextSelection.collapsed(offset: 4),
      ),
    );
    await tester.pump();
    final controller = tester.widget<TextFormField>(password).controller!;
    expect(controller.text, 'ABC');
    expect(controller.value.composing, TextRange.empty);
    expect(find.textContaining('这次输入未采用'), findsOneWidget);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'ABC!',
        selection: TextSelection.collapsed(offset: 4),
      ),
    );
    await tester.pump();
    expect(controller.text, 'ABC!');
    expect(find.textContaining('这次输入未采用'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('账户密码拒绝整段混合粘贴，用户名仍可使用中文', (tester) async {
    VaultAccount? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: AccountEditor(
          platform: platform,
          onSave: (value) async {
            saved = value;
          },
          onClose: () {},
        ),
      ),
    );
    final password = find.byKey(const ValueKey('account-password'));
    await tester.enterText(password, 'value');
    await tester.enterText(password, 'proposed全角！value');
    await tester.pump();
    expect(tester.widget<TextFormField>(password).controller!.text, 'value');
    expect(find.textContaining('这次输入未采用'), findsOneWidget);
    await tester.enterText(password, ' replacement ~ ');
    await tester.pump();
    expect(find.textContaining('这次输入未采用'), findsNothing);
    await tester.enterText(
      find.byKey(const ValueKey('account-username')),
      '账户名🔑',
    );
    await tester.tap(find.byKey(const ValueKey('account-save')));
    await tester.pump();
    expect(saved?.password, ' replacement ~ ');
    expect(saved?.username, '账户名🔑');
  });

  for (final replacement in <String?>[null, ' replacement ', '']) {
    testWidgets('保留旧 Unicode 密码或完整替换，修改为 ${replacement ?? "原值"}', (
      tester,
    ) async {
      const old = VaultAccount(
        id: 'legacy',
        platform: '测试平台',
        password: '旧🔑密码',
      );
      VaultAccount? saved;
      await tester.pumpWidget(
        MaterialApp(
          home: AccountEditor(
            platform: platform,
            account: old,
            onSave: (value) async {
              saved = value;
            },
            onClose: () {},
          ),
        ),
      );
      expect(find.textContaining('可保留原密码'), findsOneWidget);
      final notes = find.widgetWithText(TextFormField, '备注内容');
      await tester.ensureVisible(notes);
      await tester.enterText(notes, '旧账户资料✅');
      if (replacement != null) {
        final password = find.byKey(const ValueKey('account-password'));
        await tester.ensureVisible(password);
        await tester.enterText(password, replacement);
      }
      await tester.tap(find.byKey(const ValueKey('account-save')));
      await tester.pump();
      expect(saved?.password, replacement ?? old.password);
      expect(saved?.notes, '旧账户资料✅');
    });
  }

  testWidgets('默认以固定星号遮挡密码，安全复制保留 Unicode 原文', (tester) async {
    const original = ' 旧密码🔒 ';
    String? copied;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(accountChannel, (call) async {
      if (call.method == 'copy') copied = call.arguments as String;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(accountChannel, null));
    await tester.pumpWidget(
      MaterialApp(
        home: AccountDetails(
          platform: platform,
          account: const VaultAccount(
            id: 'legacy',
            platform: '测试平台',
            password: original,
          ),
          onEdit: () {},
          onDelete: () {},
        ),
      ),
    );
    expect(find.text('********'), findsOneWidget);
    expect(find.text(original), findsNothing);
    expect(find.bySemanticsLabel(RegExp('旧密码')), findsNothing);
    final copy = find.byTooltip('复制密码');
    await tester.ensureVisible(copy);
    await tester.tap(copy);
    await tester.pump();
    expect(copied, original);
    await tester.tap(find.byTooltip('显示密码'));
    await tester.pump();
    expect(find.text(original), findsOneWidget);
    expect(find.text('********'), findsNothing);
    await tester.tap(find.byTooltip('隐藏密码'));
    await tester.pump();
    expect(find.text('********'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('旧密码')), findsNothing);
  }, variant: apple);

  testWidgets(
    'editor preserves login data and binds a manually entered TOTP key',
    (tester) async {
      const initial = VaultAccount(
        id: 'test-account',
        platform: '测试平台',
        username: '用戶一',
        password: ' with spaces ',
      );
      VaultAccount? saved;
      await tester.pumpWidget(
        MaterialApp(
          theme: vaultTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: FilledButton(
                onPressed: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => AccountEditor(
                      platform: platform,
                      account: initial,
                      onSave: (record) async {
                        saved = record;
                      },
                    ),
                  ),
                ),
                child: const Text('编辑'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();
      final password = tester.widget<TextField>(
        find.descendant(
          of: find.byKey(const ValueKey('account-password')),
          matching: find.byType(TextField),
        ),
      );
      expect(password.obscureText, isTrue);
      expect(password.obscuringCharacter, '*');
      final field = find.byKey(const ValueKey('account-password'));
      expect(
        tester.getSemantics(field).value,
        isNot(contains(initial.password)),
      );
      expect(password.keyboardType, TextInputType.visiblePassword);
      expect(password.enableIMEPersonalizedLearning, isFalse);
      expect(find.byTooltip('显示密码'), findsOneWidget);
      expect(find.byTooltip('隐藏密码'), findsNothing);
      final add = find.text('添加动态验证码');
      await tester.ensureVisible(add);
      await tester.tap(add);
      await tester.pumpAndSettle();
      final seed = find.widgetWithText(TextField, '设置密钥或 otpauth 链接');
      await tester.ensureVisible(seed);
      expect(tester.widget<TextField>(seed).obscureText, isTrue);
      await tester.enterText(seed, 'jbswy3dpehpk3pxp');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(saved?.id, initial.id);
      expect(saved?.password, initial.password);
      expect(saved?.username, initial.username);
      expect(
        TotpCredential.parse(saved!.otpauthUri!).secret,
        'JBSWY3DPEHPK3PXP',
      );
      expect(find.text('编辑'), findsOneWidget);
    },
  );

  testWidgets('image import finishes before the record can be saved', (
    tester,
  ) async {
    final qr = Completer<String?>();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(accountChannel, (call) async {
      expect(call.method, 'readQr');
      expect(call.arguments, 'file');
      return qr.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(accountChannel, null));
    VaultAccount? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: AccountEditor(
          platform: platform,
          account: const VaultAccount(id: 'id', platform: '测试平台'),
          onSave: (record) async {
            saved = record;
          },
        ),
      ),
    );
    final add = find.text('添加动态验证码');
    await tester.ensureVisible(add);
    await tester.tap(add);
    await tester.pumpAndSettle();
    final scan = find.text('从图片导入');
    await tester.ensureVisible(scan);
    await tester.tap(scan);
    await tester.pump();
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '保存'))
          .onPressed,
      isNull,
    );
    qr.complete('otpauth://totp/Test?secret=JBSWY3DPEHPK3PXP&period=60');
    await tester.pumpAndSettle();
    expect(find.text('已配置动态验证码'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(TotpCredential.parse(saved!.otpauthUri!).period, 60);
  });

  testWidgets('新增账户时切换可见性保留输入、光标、密码校验，后台返回后恢复遮挡', (tester) async {
    Future<void> open(int backgroundCount) => tester.pumpWidget(
      MaterialApp(
        home: AccountEditor(
          platform: platform,
          onSave: (_) async {},
          backgroundCount: backgroundCount,
        ),
      ),
    );
    await open(0);
    final field = find.byKey(const ValueKey('account-password'));
    final editable = find.descendant(
      of: field,
      matching: find.byType(EditableText),
    );
    EditableText input() => tester.widget<EditableText>(editable);
    await Scrollable.ensureVisible(tester.element(field), alignment: .5);
    await tester.pumpAndSettle();
    await tester.enterText(field, 'aBc-123');
    await tester.pumpAndSettle();
    final value = input().controller.value;
    expect(input().obscureText, isTrue);
    await tester.tap(find.byTooltip('显示密码'));
    await tester.pump();
    expect(input().obscureText, isFalse);
    expect(input().controller.value, value);
    expect(input().focusNode.hasFocus, isTrue);
    await tester.enterText(field, '中文密码');
    await tester.pumpAndSettle();
    expect(input().controller.text, value.text);
    await tester.tap(find.byTooltip('隐藏密码'));
    await tester.pump();
    expect(input().obscureText, isTrue);
    await tester.tap(find.byTooltip('显示密码'));
    await tester.pump();
    expect(input().obscureText, isFalse);
    await open(1);
    expect(input().obscureText, isTrue);
    expect(input().controller.text, value.text);
  }, variant: apple);

  testWidgets('详情临时查看密码在切到后台、被其他页面覆盖或密码变更时失效', (tester) async {
    Future<void> open(String password) => tester.pumpWidget(
      MaterialApp(
        home: AccountDetails(
          account: VaultAccount(id: 'test', password: password),
          platform: platform,
        ),
      ),
    );
    Future<void> reveal() async {
      await tester.tap(find.byTooltip('显示密码'));
      await tester.pump();
      expect(find.text('before'), findsOneWidget);
    }

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await open('before');
    await reveal();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.text('********'), findsOneWidget);
    await reveal();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      navigator.push<void>(MaterialPageRoute(builder: (_) => const Scaffold())),
    );
    await tester.pumpAndSettle();
    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.text('********'), findsOneWidget);
    await reveal();
    await open('after');
    expect(find.text('after'), findsNothing);
    expect(find.text('********'), findsOneWidget);
  }, variant: apple);

  testWidgets('关闭密码遮挡后详情和编辑器使用明文，不显示眼睛按钮', (tester) async {
    const account = VaultAccount(
      id: 'id',
      platform: '测试平台',
      password: 'test-only-password',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: vaultTheme(),
        home: AccountDetails(
          platform: platform,
          account: account,
          maskPasswords: false,
          onEdit: () {},
          onDelete: () {},
        ),
      ),
    );
    expect(find.text(account.password), findsOneWidget);
    expect(find.byTooltip('显示密码'), findsNothing);
    expect(find.byTooltip('隐藏密码'), findsNothing);
    expect(find.byTooltip('复制密码'), findsOneWidget);
    await tester.pumpWidget(
      MaterialApp(
        home: AccountEditor(
          platform: platform,
          account: account,
          maskPasswords: false,
          onSave: (_) async {},
        ),
      ),
    );
    final editor = tester.widget<TextField>(
      find.descendant(
        of: find.byKey(const ValueKey('account-password')),
        matching: find.byType(TextField),
      ),
    );
    expect(editor.obscureText, isFalse);
    expect(editor.controller!.text, account.password);
    expect(find.byTooltip('显示密码'), findsNothing);
    expect(find.byTooltip('隐藏密码'), findsNothing);
  }, variant: apple);

  testWidgets('未设置的密码不显示掩码，关联账户的本平台密码默认遮挡', (tester) async {
    Future<void> open(VaultAccount account) => tester.pumpWidget(
      MaterialApp(
        home: AccountDetails(account: account, platform: platform),
      ),
    );
    await open(const VaultAccount(id: 'empty', username: '测试用户'));
    expect(find.text('未设置'), findsOneWidget);
    expect(find.text('********'), findsNothing);
    expect(find.byTooltip('复制密码'), findsNothing);
    expect(find.byTooltip('显示密码'), findsNothing);

    await open(
      const VaultAccount(
        id: 'linked',
        loginAccountId: 'provider',
        password: 'p',
      ),
    );
    expect(find.text('本平台密码'), findsOneWidget);
    expect(find.text('********'), findsOneWidget);
    expect(find.text('p'), findsNothing);
    expect(find.byTooltip('复制本平台密码'), findsOneWidget);
    await tester.tap(find.byTooltip('显示密码'));
    await tester.pump();
    expect(find.text('p'), findsOneWidget);
    await open(const VaultAccount(id: 'provider', password: 'provider-value'));
    expect(find.text('provider-value'), findsNothing);
    expect(find.text('********'), findsOneWidget);
  }, variant: apple);
}
