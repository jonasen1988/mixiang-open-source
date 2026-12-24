import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/ui/home.dart';
import 'package:keyfolio/ui/library.dart';
import 'package:keyfolio/vault/vault.dart';

class _SearchVault extends VaultController {
  static const work = VaultPlatform(id: 'work', name: '示例云');
  static const other = VaultPlatform(id: 'other', name: '其他平台');

  @override
  bool get unlocked => true;

  @override
  List<VaultPlatform> get platforms => const [work, other];

  @override
  List<VaultAccount> get accounts => [
    VaultAccount(
      id: 'demo',
      platformId: work.id,
      platform: work.name,
      label: '演示账户',
      username: 'demo@example.test',
      password: 'excluded-password',
      otpauthUri: 'excluded-otp',
      expiresAt: DateTime(2099),
      assets: [
        VaultAsset(
          id: 'server',
          name: 'Web 服务器',
          notes: '示例内容\n地址 192.0.2.15\n节点 TestNode',
          expiresAt: DateTime(2099, 2),
        ),
        VaultAsset(id: 'license', name: '软件许可证', expiresAt: DateTime(2099, 3)),
      ],
    ),
    const VaultAccount(
      id: 'second',
      platformId: 'work',
      platform: '示例云',
      label: '其他账户',
      assets: [
        VaultAsset(id: 'second-server', name: '备用服务器'),
        VaultAsset(id: 'unnamed', name: ' ', notes: '无标题示例备注'),
      ],
    ),
  ];
}

void main() {
  testWidgets(
    '点搜索结果直达对应资产，返回仍在原搜索结果',
    (tester) async {
      final vault = _SearchVault();
      addTearDown(vault.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: VaultHome(vault: vault, onLock: () {}, openedFromICloud: false),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '192');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Web 服务器'));
      await tester.pumpAndSettle();
      expect(find.text('资产详情'), findsOneWidget);
      expect(find.textContaining('192.0.2.15'), findsOneWidget);
      expect(find.byTooltip('复制资产备注'), findsOneWidget);
      expect(find.text('软件许可证'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('192'), findsOneWidget);
      expect(find.text('Web 服务器'), findsOneWidget);
      expect(find.textContaining('192.0.2.15'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
    variant: TargetPlatformVariant({TargetPlatform.macOS, TargetPlatform.iOS}),
  );

  for (final (screen, platform, expiries) in [
    ('我的平台', null, false),
    ('平台内账户', _SearchVault.work, false),
    ('到期清单', null, true),
  ]) {
    testWidgets('$screen可用资产名称和多行备注片段定位账户，列表不展示备注', (tester) async {
      final vault = _SearchVault();
      addTearDown(vault.dispose);
      String? opened;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VaultLibrary(
              vault: vault,
              expiries: expiries,
              platform: platform,
              onPlatform: (_) {},
              onManagePlatform: (_) {},
              onAddAccount: () {},
              onAccount: (account) => opened = account.id,
              canAskNotifications: false,
              notificationMessage: '',
              onEnableNotifications: () {},
            ),
          ),
        ),
      );

      final search = find.byType(TextField);
      for (final query in ['excluded-password', 'excluded-otp']) {
        await tester.enterText(search, query);
        await tester.pump();
        expect(find.text('没有匹配的结果'), findsOneWidget);
      }
      for (final query in ['weB', '  tEsTnO  ', '192']) {
        await tester.enterText(search, query);
        await tester.pump();
        expect(find.text('Web 服务器'), findsOneWidget);
        expect(find.text('软件许可证'), findsNothing);
        expect(find.text('备用服务器'), findsNothing);
        expect(find.text('其他平台'), findsNothing);
        expect(find.text('其他账户'), findsNothing);
        expect(find.textContaining('192.0.2.15'), findsNothing);
        expect(find.textContaining('示例内容'), findsNothing);
        if (expiries) {
          expect(find.byType(ListTile), findsOneWidget);
        } else {
          expect(find.text('示例云'), findsOneWidget);
          expect(find.text('演示账户'), findsOneWidget);
        }
      }
      await tester.tap(find.text('Web 服务器'));
      expect(opened, 'demo');

      if (!expiries) {
        await tester.enterText(search, '服务器');
        await tester.pump();
        expect(find.text('Web 服务器'), findsOneWidget);
        expect(find.text('备用服务器'), findsOneWidget);
        await tester.tap(find.text('备用服务器'));
        expect(opened, 'second');

        await tester.enterText(search, '无标题');
        await tester.pump();
        expect(find.text('未命名资产'), findsOneWidget);
        expect(find.textContaining('无标题示例备注'), findsNothing);
      }

      await tester.tap(find.byTooltip('清除搜索'));
      await tester.pump();
      if (expiries) {
        expect(find.text('软件许可证'), findsOneWidget);
      } else {
        expect(find.text('Web 服务器'), findsNothing);
        expect(find.text(platform == null ? '其他平台' : '其他账户'), findsOneWidget);
      }
    });
  }
}
