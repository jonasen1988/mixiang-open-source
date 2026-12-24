import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/accounts/account_details.dart';
import 'package:keyfolio/accounts/quick_account_row.dart';
import 'package:keyfolio/accounts/reminders.dart';
import 'package:keyfolio/ui/home.dart';
import 'package:keyfolio/ui/vault_resume_location.dart';
import 'package:keyfolio/ui/quick_find.dart';
import 'package:keyfolio/ui/style.dart';
import 'package:keyfolio/vault/vault.dart';

const _baidu = VaultPlatform(id: 'baidu', name: '百度');
const _number = VaultPlatform(id: 'numeric', name: '7 天服务');
const _otp = 'JBSWY3DPEHPK3PXP';
const _password = 'sample-credential-only';
const _asset = VaultAsset(id: 'asset-1', name: '云服务器', notes: '示例节点');
const _work = VaultAccount(
  id: 'work',
  platformId: 'baidu',
  platform: '百度',
  label: '工作账户',
  username: 'sample@example.test',
  password: _password,
  otpauthUri: _otp,
  assets: [_asset],
);
const _personal = VaultAccount(
  id: 'personal',
  platformId: 'baidu',
  platform: '百度',
  label: '个人账户',
);

class _QuickVault extends VaultController {
  _QuickVault(this.platforms, this.accounts);
  @override
  bool get unlocked => true;
  @override
  final List<VaultPlatform> platforms;
  @override
  final List<VaultAccount> accounts;
}

void main() {
  test('快速定位位置随页面恢复，兼容旧数据并校正越界位置', () {
    final location = VaultResumeLocation()
      ..jumpPosition = const Alignment(.5, -.75);
    final restored = VaultResumeLocation()..restore(location.toMap());
    expect(restored.jumpPosition, location.jumpPosition);
    restored.restore({
      'jumpPosition': [-3, 9],
    });
    expect(restored.jumpPosition, Alignment.bottomLeft);
    restored.restore({
      'jumpPosition': [double.nan, 0],
    });
    expect(restored.jumpPosition, Alignment.centerLeft);
    restored.restore({});
    expect(restored.jumpPosition, Alignment.centerLeft);
  });
  final both = TargetPlatformVariant({
    TargetPlatform.iOS,
    TargetPlatform.macOS,
  });
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);
  late List<String> copies;
  Future<void> open(
    WidgetTester tester,
    List<VaultPlatform> platforms, [
    List<VaultAccount> accounts = const [],
  ]) async {
    final vault = _QuickVault(platforms, accounts);
    addTearDown(vault.dispose);
    tester.platformDispatcher.localesTestValue = const [Locale('zh', 'CN')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = defaultTargetPlatform == TargetPlatform.macOS
        ? const Size(1140, 820)
        : const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger = tester.binding.defaultBinaryMessenger;
    copies = [];
    messenger.setMockMethodCallHandler(accountChannel, (call) async {
      if (call.method == 'copy') copies.add(call.arguments as String);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(accountChannel, null));
    await tester.pumpWidget(
      MaterialApp(
        theme: vaultTheme(),
        home: VaultHome(vault: vault, onLock: () {}, openedFromICloud: false),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.tap(find.text(text));
    await tester.pumpAndSettle();
  }

  Future<void> search(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pumpAndSettle();
  }

  Future<void> command(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
  }

  testWidgets('无数字平台仅显示 ABC，拼音首字母只在展开后出现，点选后收起', (tester) async {
    await open(tester, const [_baidu, VaultPlatform(id: 'g', name: 'GitHub')]);
    expect(find.text('ABC'), findsOneWidget);
    expect(find.text('123'), findsNothing);
    expect(find.text('B'), findsNothing);
    await tap(tester, 'ABC');
    expect(find.text('B'), findsOneWidget);
    expect(find.text('G'), findsOneWidget);
    expect(find.text('A'), findsNothing);
    await tap(tester, 'B');
    expect(find.text('G'), findsNothing);
    expect(find.text('B'), findsNothing);
    expect(find.text('百度').hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: both);

  testWidgets('iPhone 定位入口拖到右下角后，所有字母仍能点选并收起', (tester) async {
    await open(tester, [
      _number,
      for (final c in 'ABCDEFGHIJKLMNOPQRSTUVWXYZ'.split(''))
        VaultPlatform(id: c, name: '$c cloud'),
    ]);
    final letters = find.text('ABC');
    await tester.drag(letters, const Offset(1000, 1000));
    await tester.pumpAndSettle();
    expect(letters.hitTestable(), findsOneWidget);
    await tap(tester, 'ABC');
    for (final c in 'ABCDEFGHIJKLMNOPQRSTUVWXYZ'.split('')) {
      expect(find.text(c).hitTestable(), findsOneWidget);
    }
    await tap(tester, 'A');
    expect(find.text('B'), findsNothing);
    expect(letters.hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('全数字开头的平台仅显示 123，只提供实际存在的数字', (tester) async {
    await open(tester, const [
      VaultPlatform(id: 'zero', name: '0 云盘'),
      _number,
    ]);
    expect(find.text('ABC'), findsNothing);
    expect(find.text('123'), findsOneWidget);
    await tap(tester, '123');
    expect(find.text('0'), findsOneWidget);
    expect(find.text('6'), findsNothing);
    await tap(tester, '7');
    expect(find.text('0'), findsNothing);
    expect(find.text('7 天服务').hitTestable(), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: both);

  testWidgets('搜索后入口随结果收缩，平台、账户及资产支持拼音，密码和 2FA 密钥不参与搜索', (tester) async {
    await open(tester, const [_number, _baidu], const [_work, _personal]);
    expect(find.text('123'), findsOneWidget);
    expect(find.text('ABC'), findsOneWidget);
    await search(tester, '7 天');
    expect(find.text('123'), findsOneWidget);
    expect(find.text('ABC'), findsNothing);
    for (final needle in [_password, _otp]) {
      await search(tester, needle);
      expect(find.text('没有匹配的结果'), findsOneWidget);
      expect(find.text('ABC'), findsNothing);
      expect(find.text('123'), findsNothing);
    }
    await search(tester, 'baidu');
    expect(find.text('百度'), findsOneWidget);
    expect(find.text('ABC'), findsOneWidget);
    expect(find.text('123'), findsNothing);
    await search(tester, 'gongzuo');
    await tap(tester, '百度');
    expect(find.text('工作账户'), findsOneWidget);
    expect(find.text('个人账户'), findsNothing);
    await search(tester, 'yunfuwuqi');
    expect(find.text('云服务器'), findsOneWidget);
    expect(find.text('示例节点'), findsNothing);
    await tap(tester, '云服务器');
    expect(find.text('资产详情'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('yunfuwuqi'), findsOneWidget);
    expect(find.text('云服务器'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: both);

  testWidgets('长列表一跳至 Z 组，展开复制密码和动态码后留在原地，详情返回保留展开和位置', (tester) async {
    await open(
      tester,
      [
        for (var i = 0; i < 120; i++)
          VaultPlatform(id: 'a$i', name: 'Alpha $i'),
        for (var i = 0; i < 22; i++) VaultPlatform(id: 'z$i', name: 'Zulu $i'),
      ],
      const [
        VaultAccount(
          id: 'z-work',
          platformId: 'z0',
          platform: 'Zulu 0',
          label: '常用账户',
          password: _password,
          otpauthUri: _otp,
          assets: [_asset],
        ),
        VaultAccount(
          id: 'z-second',
          platformId: 'z0',
          platform: 'Zulu 0',
          label: '备用账户',
        ),
      ],
    );
    final jump = find.text('ABC');
    await tester.drag(jump, const Offset(130, -140));
    await tester.pumpAndSettle();
    final moved = tester.getCenter(jump);
    final anchor = find.text('Zulu 0').hitTestable();
    expect(anchor, findsNothing);
    await tap(tester, 'ABC');
    await tap(tester, 'Z');
    expect(anchor, findsOneWidget);
    expect(find.text('Z'), findsNothing);
    await tap(tester, 'Zulu 0');
    expect(find.byType(QuickAccountRow), findsNWidgets(2));
    expect(find.text('2FA'), findsOneWidget);
    expect(find.text(_password), findsNothing);
    expect(find.text('复制密码'), findsOneWidget);
    final position = tester.getTopLeft(anchor);
    await tap(tester, '复制密码');
    await tester.tap(find.byTooltip('复制验证码'));
    await tester.pumpAndSettle();
    expect(copies, [_password, matches(RegExp(r'^\d{6}$'))]);
    expect(tester.getTopLeft(anchor), position);
    await tap(tester, '1 项资产');
    expect(find.byType(AccountDetails), findsOneWidget);
    expect(find.text('云服务器'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('常用账户').hitTestable(), findsOneWidget);
    expect(find.text('备用账户').hitTestable(), findsOneWidget);
    expect(tester.getTopLeft(anchor).dy, closeTo(position.dy, 1));
    expect(tester.getCenter(jump), moved);
    await tap(tester, 'Zulu 0');
    expect(find.byType(QuickAccountRow), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: both);

  testWidgets('Mac ⌘F 聚焦平台筛选，⌘K 独立查找并跳转资产，不更改原筛选', (tester) async {
    await open(tester, const [_number, _baidu], const [_work, _personal]);
    await command(tester, LogicalKeyboardKey.keyF);
    expect(
      tester.widget<TextField>(find.byType(TextField)).focusNode?.hasFocus,
      isTrue,
    );
    await search(tester, '7 天');
    await command(tester, LogicalKeyboardKey.keyK);
    final finder = find.byType(QuickFind);
    expect(finder, findsOneWidget);
    final input = find.descendant(of: finder, matching: find.byType(TextField));
    await tester.enterText(input, 'yunfuwuqi');
    await tester.pumpAndSettle();
    await tap(tester, '云服务器');
    expect(find.text('资产详情'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(finder, findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(finder, findsNothing);
    expect(find.text('7 天'), findsOneWidget);
    expect(find.text('ABC'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: mac);
}
