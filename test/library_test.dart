import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/ui/library.dart';
import 'package:keyfolio/ui/settings.dart';
import 'package:keyfolio/vault/vault.dart';

import 'search_keyboard.dart';

class _Library extends VaultController {
  static const work = VaultPlatform(id: 'work', name: '示例平台');
  static const empty = VaultPlatform(id: 'empty', name: '空平台');
  @override
  List<VaultPlatform> get platforms => [empty, work];
  @override
  List<VaultAccount> get accounts => [
    VaultAccount(
      id: 'first',
      platformId: work.id,
      platform: work.name,
      username: '工作账号',
      expiresAt: DateTime(2099, 3),
      assets: [
        VaultAsset(
          id: 'license',
          name: '许可证',
          type: '软件授权',
          identifier: 'ABC-003',
          expiresAt: DateTime(2020, 3),
        ),
      ],
    ),
    const VaultAccount(
      id: 'second',
      platformId: 'work',
      platform: '示例平台',
      username: '个人账号',
    ),
  ];
}

void main() {
  for (final (name, platform, expiries, result, excluded) in [
    ('平台', null, false, '示例平台', '空平台'),
    ('平台账户', _Library.work, false, '工作账号', '个人账号'),
    ('到期项目', null, true, '许可证', '工作账号'),
  ]) {
    testWidgets('iPhone 在$name搜索时点空白收起键盘，再次搜索后可直接点开结果', (tester) async {
      final vault = _Library();
      addTearDown(vault.dispose);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      String? opened;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VaultLibrary(
              vault: vault,
              platform: platform,
              expiries: expiries,
              onPlatform: (p) => opened = p?.id,
              onAccount: (a) => opened = a.id,
              onManagePlatform: (_) {},
              onAddAccount: () {},
              canAskNotifications: false,
              notificationMessage: '',
              onEnableNotifications: () {},
            ),
          ),
        ),
      );
      await dismissSearchKeyboardAndRefocus(
        tester,
        find.byType(TextField),
        '许可',
      );
      expect(find.text(excluded), findsNothing);
      await tester.tap(find.text(result));
      await tester.pump();
      expect(opened, platform == null && !expiries ? 'work' : 'first');
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }

  testWidgets('平台搜索可定位资产；到期清单逐条展示，并打开所属账户', (tester) async {
    final vault = _Library();
    VaultAccount? opened;
    VaultPlatform? selected;
    bool expiries = false;
    Widget screen() => MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, update) => VaultLibrary(
            key: ValueKey((expiries, selected?.id)),
            vault: vault,
            expiries: expiries,
            platform: selected,
            onPlatform: (value) => update(() => selected = value),
            onManagePlatform: (_) {},
            onAddAccount: () {},
            onAccount: (a) => opened = a,
            canAskNotifications: false,
            notificationMessage: '',
            onEnableNotifications: () {},
          ),
        ),
      ),
    );
    await tester.pumpWidget(screen());
    expect(find.text('添加平台'), findsOneWidget);
    expect(find.text('添加账户'), findsNothing);
    double rowY(String name) => tester.getTopLeft(find.text(name)).dy;
    expect(rowY('空平台'), lessThan(rowY('示例平台')));
    await tester.enterText(find.byType(TextField), '平台');
    await tester.pump();
    expect(rowY('空平台'), lessThan(rowY('示例平台')));
    for (final query in ['软件授权', 'ABC-003']) {
      await tester.enterText(find.byType(TextField), query);
      await tester.pump();
      expect(find.text('空平台'), findsNothing);
      expect(find.text('示例平台'), findsNothing);
    }
    await tester.enterText(find.byType(TextField), '许可证');
    await tester.pump();
    expect(find.text('示例平台'), findsOneWidget);
    await tester.tap(find.text('示例平台'));
    await tester.pump();
    expect(find.text('添加账户'), findsOneWidget);
    expect(find.text('工作账号'), findsOneWidget);
    expect(find.text('个人账号'), findsOneWidget);
    for (final query in ['软件授权', 'ABC-003']) {
      await tester.enterText(find.byType(TextField), query);
      await tester.pump();
      expect(find.text('工作账号'), findsNothing);
    }
    await tester.enterText(find.byType(TextField), '许可');
    await tester.pump();
    expect(find.text('工作账号'), findsOneWidget);
    selected = null;
    expiries = true;
    await tester.pumpWidget(screen());
    expect(find.text('1 项已到期 · 1 项有效'), findsOneWidget);
    for (final query in ['软件授权', 'ABC-003']) {
      await tester.enterText(find.byType(TextField), query);
      await tester.pump();
      expect(find.text('许可证'), findsNothing);
    }
    await tester.enterText(find.byType(TextField), '许可');
    await tester.pump();
    await tester.tap(find.text('许可证'));
    expect(opened?.id, 'first');
    vault.dispose();
  });

  testWidgets('设置的同步开关无需选择位置，并保留立即同步和关闭操作', (tester) async {
    final vault = _Library();
    bool enabled = false;
    final changes = <bool>[];
    int syncs = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: StatefulBuilder(
              builder: (context, update) => VaultSettings(
                vault: vault,
                cloudEnabled: enabled,
                syncing: false,
                syncMessage: '',
                uploadMessage: '',
                fileDownloadFraction: null,
                lastSync: null,
                useICloudVault: null,
                onToggleCloud: (value) async {
                  changes.add(value);
                  update(() => enabled = value);
                },
                onSync: () async {
                  syncs++;
                },
                onRestore: () {},
              ),
            ),
          ),
        ),
      ),
    );
    final toggle = find.byKey(const ValueKey('icloud-sync-toggle'));
    final now = find.byKey(const ValueKey('icloud-sync-now'));
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(changes, [true]);
    expect(find.byType(Dialog), findsNothing);
    for (final label in [
      '更改同步位置',
      '更多同步方式',
      'CloudKit 私有数据库',
      'iCloud 云盘文件夹',
    ]) {
      expect(find.text(label), findsNothing);
    }
    await tester.ensureVisible(now);
    await tester.tap(now);
    await tester.pumpAndSettle();
    expect(syncs, 1);
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(changes, [true, false]);
    expect(now, findsNothing);
    vault.dispose();
  });
}
