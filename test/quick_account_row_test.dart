import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/accounts/quick_account_row.dart';
import 'package:keyfolio/accounts/reminders.dart';
import 'package:keyfolio/accounts/totp.dart';
import 'package:keyfolio/ui/style.dart';
import 'package:keyfolio/vault/vault.dart';

void main() {
  const secret = 'JBSWY3DPEHPK3PXP';
  const account = VaultAccount(
    id: 'a',
    label: '工作',
    platform: 'Example',
    username: 'example@example.net',
    password: ' sample ',
    otpauthUri: secret,
    assets: [VaultAsset(id: 'a1', name: '示例')],
  );
  late List<String> copies;
  late int opens;
  setUp(() {
    copies = [];
    opens = 0;
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    binding.platformDispatcher.localesTestValue = const [Locale('zh', 'CN')];
    addTearDown(binding.platformDispatcher.clearLocalesTestValue);
    final messenger = binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(accountChannel, (call) async {
      expect(call.method, 'copy');
      copies.add(call.arguments as String);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(accountChannel, null));
  });

  Widget app({
    double width = 660,
    double scale = 1,
    VaultAccount entry = account,
    VaultAccount? provider,
    bool enabled = true,
  }) => MaterialApp(
    theme: vaultTheme(),
    home: Scaffold(
      body: Align(
        alignment: Alignment.topCenter,
        child: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: SizedBox(
            width: width,
            child: TickerMode(
              enabled: enabled,
              child: QuickAccountRow(
                account: entry,
                provider: provider,
                onOpen: () => opens++,
              ),
            ),
          ),
        ),
      ),
    ),
  );

  testWidgets('宽屏单行，账户和资产打开详情，密码与动态口令独立安全复制', (tester) async {
    await tester.pumpWidget(app());
    expect(find.text(' sample '), findsNothing);
    expect(find.text(account.username), findsOneWidget);
    final password = find.text('复制密码');
    final code = find.byTooltip('复制验证码');
    expect(find.textContaining(RegExp(r'^\d{3} \d{3}$')), findsOneWidget);
    expect(
      tester
          .widget<CircularProgressIndicator>(
            find.byType(CircularProgressIndicator),
          )
          .value,
      inInclusiveRange(0, 1),
    );
    expect(
      tester.getCenter(password).dx,
      greaterThan(tester.getCenter(code).dx),
    );
    expect(
      tester.getCenter(code).dx,
      greaterThan(tester.getCenter(find.text('1 项资产')).dx),
    );
    await tester.tap(find.text('工作'));
    await tester.tap(find.text('1 项资产'));
    expect(opens, 2);
    await tester.tap(password);
    await tester.pump();
    expect(copies, [' sample ']);
    final config = TotpCredential.parse(secret);
    final before = config.codeAt(DateTime.now());
    await tester.tap(code);
    await tester.pump();
    expect(copies, hasLength(2));
    expect(copies.last, anyOf(before, config.codeAt(DateTime.now())));
    expect(opens, 2);
  });

  testWidgets('手机上下布局，窄屏放大字体和 8 位验证码不溢出', (tester) async {
    await tester.pumpWidget(app(width: 285));
    expect(
      tester.getTopLeft(find.text('复制密码')).dy,
      greaterThan(tester.getBottomLeft(find.text('工作')).dy),
    );
    await tester.pumpWidget(
      app(
        width: 223,
        scale: 1.8,
        entry: const VaultAccount(
          id: 'a',
          username: 'long-email-address-for-layout@example.org',
          password: 'fake',
          otpauthUri: 'otpauth://totp/sample?secret=$secret&digits=8&period=60',
        ),
      ),
    );
    expect(find.textContaining(RegExp(r'^\d{4} \d{4}$')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未配置验证码不留占位，关联账户不借用凭据', (tester) async {
    await tester.pumpWidget(
      app(
        entry: const VaultAccount(id: 'b', password: 'test'),
      ),
    );
    expect(find.byTooltip('复制验证码'), findsNothing);
    expect(find.text('复制密码'), findsOneWidget);
    await tester.pumpWidget(
      app(
        entry: const VaultAccount(id: 'b', loginAccountId: 'a'),
        provider: account,
      ),
    );
    expect(find.text('使用 Example 登录'), findsOneWidget);
    expect(find.byTooltip('复制验证码'), findsNothing);
    expect(find.text('复制密码'), findsNothing);
    await tester.tap(find.text('详情'));
    expect(opens, 1);
    expect(copies, isEmpty);
  });

  testWidgets('退到后台及屏蔽页面时停止展示口令，恢复和重新绑定后刷新', (tester) async {
    await tester.pumpWidget(app());
    expect(find.text('2FA'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(find.text('2FA'), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.text('2FA'), findsOneWidget);
    await tester.pumpWidget(app(enabled: false));
    expect(find.text('2FA'), findsNothing);
    await tester.pumpWidget(app());
    expect(find.text('2FA'), findsOneWidget);
    await tester.pumpWidget(
      app(
        entry: const VaultAccount(id: 'a', otpauthUri: 'bad!'),
      ),
    );
    expect(find.text('密钥无效，请重新绑定'), findsOneWidget);
    expect(find.byTooltip('复制验证码'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('复制失败只显示反馈，不展示原文', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      accountChannel,
      (_) async => throw PlatformException(code: 'copy'),
    );
    await tester.pumpWidget(app());
    await tester.tap(find.text('复制密码'));
    await tester.pump();
    expect(find.text('复制失败，请重试'), findsOneWidget);
    expect(find.text(account.password), findsNothing);
  });
}
