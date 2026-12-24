import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/plugins/app_privacy.dart';
import 'package:keyfolio/plugins/app_privacy_menu.dart';
import 'package:keyfolio/ui/library.dart';
import 'package:keyfolio/ui/settings.dart';
import 'package:keyfolio/vault/vault.dart';

void main() {
  const channel = MethodChannel('vault/app-privacy');
  const off = {
    'supported': true,
    'enabled': false,
    'authorized': false,
    'hidden': false,
    'count': 0,
  };
  final on = {...off, 'enabled': true, 'authorized': true};
  late List<String> calls;
  late Map<String, Object> status;
  late Object? Function(String) handle;

  setUp(() {
    calls = [];
    status = {...off};
    handle = (_) => status;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return handle(call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: AppPrivacyPage()));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  Future<AppPrivacyMenu> openLibrary(WidgetTester tester) async {
    final vault = VaultController();
    final menu = AppPrivacyMenu()..restore('demo-vault');
    addTearDown(vault.dispose);
    addTearDown(menu.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VaultLibrary(
            vault: vault,
            privacyMenu: menu,
            platform: null,
            expiries: false,
            onPlatform: (_) {},
            onAccount: (_) {},
            onManagePlatform: (_) {},
            onAddAccount: () {},
            canAskNotifications: false,
            notificationMessage: '',
            onEnableNotifications: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return menu;
  }

  Future<void> search(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pumpAndSettle();
  }

  testWidgets('首次设置需要用户确认，公开命令无法重设已保存的开启密码', (tester) async {
    const password = 'Demo-App-1';
    var configured = false;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      calls.add(call.method);
      switch (call.method) {
        case 'menuState':
          return {
            'visible': false,
            'needsSetup': !configured,
            if (configured) 'customLength': password.length,
          };
        case 'setupMenuPassword':
          expect(call.arguments, {'next': password});
          configured = true;
          return true;
        case 'revealMenu':
          return configured && call.arguments == password;
        default:
          return null;
      }
    });
    final menu = await openLibrary(tester);
    await search(tester, '/privacy');
    expect(find.text('设置开启密码'), findsOneWidget);
    expect(find.text('当前开启密码'), findsNothing);
    await tap(tester, '取消');
    expect(menu.visible, isFalse);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    await search(tester, '/privacy');
    final fields = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    expect(fields, findsNWidgets(2));
    await tester.enterText(fields.first, password);
    await tester.enterText(fields.last, 'different');
    await tap(tester, '保存');
    expect(find.text('两次输入的新开启密码不一致。'), findsOneWidget);
    expect(calls, ['menuState']);
    await tester.enterText(fields.last, password);
    await tap(tester, '保存');
    expect(menu.visible, isTrue);
    expect(calls, ['menuState', 'setupMenuPassword']);
    menu.conceal();
    menu.restore('demo-vault');
    await tester.pumpAndSettle();
    await search(tester, '/privacy');
    expect(find.byType(AlertDialog), findsNothing);
    expect(menu.visible, isFalse);
    await search(tester, password);
    expect(menu.visible, isTrue);
    expect(calls.where((m) => m == 'setupMenuPassword'), hasLength(1));
    expect(calls.last, 'revealMenu');
  }, skip: !AppPrivacyMenu.included);

  testWidgets('首次设置期间切到后台，关闭对话框且不显示插件菜单', (tester) async {
    handle = (_) => {'visible': false, 'needsSetup': true};
    final menu = await openLibrary(tester);
    await search(tester, '/privacy');
    expect(find.byType(AlertDialog), findsOneWidget);
    menu.conceal();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(menu.visible, isFalse);
    expect(calls, ['menuState', 'concealMenu']);
  }, skip: !AppPrivacyMenu.included);

  testWidgets('系统未提供首次设置能力时，公开命令不触发设置', (tester) async {
    handle = (_) => {'visible': false};
    final menu = await openLibrary(tester);
    await search(tester, '/privacy');
    expect(find.byType(AlertDialog), findsNothing);
    expect(menu.visible, isFalse);
    expect(calls, ['menuState']);
  }, skip: !AppPrivacyMenu.included);

  testWidgets('进入插件不申请授权，可选择、取消、隐藏、恢复并停用', (tester) async {
    int? picked = 2;
    handle = (method) => status = switch (method) {
      'enable' => {...on},
      'pick' => {...status, 'count': picked ?? status['count']!},
      'hide' => {...status, 'hidden': true},
      'show' => {...status, 'hidden': false},
      'disable' => {...off},
      _ => status,
    };
    await open(tester);
    expect(calls, ['status']);
    expect(find.text('选择应用'), findsNothing);
    await tap(tester, '启用应用隐藏');
    await tap(tester, '隐藏所选应用');
    expect(calls, ['status', 'enable']);
    await tap(tester, '选择应用');
    expect(find.text('已选择 2 个应用'), findsOneWidget);
    picked = null;
    await tap(tester, '选择应用');
    expect(find.text('已选择 2 个应用'), findsOneWidget);
    await tap(tester, '隐藏所选应用');
    expect(find.text('恢复显示'), findsOneWidget);
    await tap(tester, '恢复显示');
    expect(find.text('已选择 2 个应用'), findsOneWidget);
    await tap(tester, '隐藏所选应用');
    await tap(tester, '启用应用隐藏');
    expect(find.text('选择应用'), findsNothing);
    expect(status, equals(off));
    expect(calls, [
      'status',
      'enable',
      'pick',
      'pick',
      'hide',
      'show',
      'hide',
      'disable',
    ]);
  });

  testWidgets('撤销授权后刷新状态且重新授权须由本人触发', (tester) async {
    status = {...on, 'count': 1};
    handle = (method) {
      if (method == 'hide') {
        status = {...status, 'authorized': false};
        throw PlatformException(code: 'authorization', message: '屏幕使用时间授权已关闭。');
      }
      if (method == 'enable') status = {...on};
      return status;
    };
    await open(tester);
    await tap(tester, '隐藏所选应用');
    expect(calls, ['status', 'hide', 'status']);
    expect(find.text('屏幕使用时间授权已关闭。'), findsOneWidget);
    expect(find.text('选择应用'), findsNothing);
    await tap(tester, '重新授权');
    expect(calls.last, 'enable');
    expect(find.text('选择应用'), findsOneWidget);
  });

  testWidgets('冷启动授权未确认时可以直接恢复此前隐藏的应用', (tester) async {
    status = {...on, 'authorized': false, 'hidden': true, 'count': 2};
    handle = (method) => status = switch (method) {
      'show' => {...status, 'hidden': false},
      'disable' => {...off},
      _ => status,
    };
    await open(tester);
    expect(find.text('重新授权'), findsOneWidget);
    expect(find.text('选择应用'), findsNothing);
    await tap(tester, '恢复显示');
    expect(calls, ['status', 'show']);
    expect(find.text('恢复显示'), findsNothing);
    expect(find.text('隐藏所选应用'), findsNothing);
    expect(find.text('重新授权'), findsOneWidget);
    await tap(tester, '启用应用隐藏');
    expect(calls, ['status', 'show', 'disable']);
  });

  testWidgets('未支持的系统不出现操作开关，返回前台只刷新状态', (tester) async {
    status = {...off, 'supported': false};
    await open(tester);
    expect(find.text('此插件需要 iOS 16 或更高版本。'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(calls, ['status', 'status']);
  });

  testWidgets('Android 普通安装不会申请管理员权限，创建工作资料前先显示说明', (tester) async {
    status = {...off, 'android': true, 'canProvision': true};
    await open(tester);
    expect(calls, ['status']);
    expect(find.text('启用应用隐藏'), findsNothing);
    expect(find.textContaining('屏幕使用时间'), findsNothing);
    await tap(tester, '了解如何创建工作资料');
    expect(find.textContaining('删除工作资料会清除'), findsOneWidget);
    expect(calls, ['status']);
    await tap(tester, '取消');
    expect(calls, ['status']);
    await tap(tester, '了解如何创建工作资料');
    await tester.ensureVisible(find.text('前往系统创建工作资料'));
    await tap(tester, '前往系统创建工作资料');
    expect(calls, ['status', 'androidProvision']);
    expect(find.text('选择应用'), findsNothing);
  });

  testWidgets('Android 工作资料不可用时解释委派限制，不提供越权入口', (tester) async {
    status = {...off, 'android': true, 'canProvision': false};
    await open(tester);
    expect(find.textContaining('Android 8 及以上'), findsOneWidget);
    expect(find.textContaining('当前设备或策略不允许'), findsOneWidget);
    expect(find.text('了解如何创建工作资料'), findsNothing);
    expect(find.text('启用应用隐藏'), findsNothing);
    await tap(tester, '重新检查授权');
    expect(calls, ['status', 'status']);
  });

  testWidgets('Android 委派授权后明确选择、隐藏和恢复应用，撤销授权后禁止继续', (tester) async {
    status = {...on, 'android': true, 'role': 'delegate'};
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'androidApps':
          return [
            {'name': '示例应用', 'package': 'org.example.demo', 'selected': false},
          ];
        case 'androidSelect':
          expect(call.arguments, ['org.example.demo']);
          status['count'] = 1;
        case 'hide':
          status['hidden'] = true;
        case 'show':
          status['hidden'] = false;
      }
      return status;
    });
    await open(tester);
    expect(find.textContaining('委派应用访问权限'), findsOneWidget);
    expect(find.text('前往系统创建工作资料'), findsNothing);
    await tap(tester, '选择应用');
    expect(find.text('org.example.demo'), findsOneWidget);
    await tap(tester, '示例应用');
    await tap(tester, '保存');
    expect(calls, ['status', 'androidApps', 'androidSelect']);
    await tap(tester, '隐藏所选应用');
    expect(find.textContaining('有 1 个应用待恢复'), findsOneWidget);
    await tap(tester, '恢复显示');
    expect(calls.last, 'show');
    await tap(tester, '选择应用');
    status = {...status, 'authorized': false, 'role': '', 'hidden': true};
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('org.example.demo'), findsNothing);
    expect(find.text('隐藏所选应用'), findsNothing);
    expect(find.textContaining('切勿清除秘箱数据'), findsOneWidget);
    expect(calls.last, 'status');
  });

  testWidgets('锁定撤掉插件页时也结束还在等待的原生选取', (tester) async {
    final picker = Completer<Map<String, Object>>();
    status = {...on};
    handle = (method) => method == 'pick' ? picker.future : status;
    await open(tester);
    await tester.tap(find.text('选择应用'));
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    picker.complete(status);
    await tester.pumpAndSettle();
    expect(calls, ['status', 'pick', 'dismiss']);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    '保险箱锁定时设置不展示插件，也不会发起系统权限请求',
    (tester) async {
      final vault = VaultController();
      addTearDown(vault.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: VaultSettings(
                vault: vault,
                cloudEnabled: false,
                syncing: false,
                syncMessage: '',
                uploadMessage: '',
                fileDownloadFraction: null,
                lastSync: null,
                onToggleCloud: (_) async {},
                onSync: () async {},
                onRestore: () {},
              ),
            ),
          ),
        ),
      );
      expect(find.text('插件'), findsNothing);
      expect(find.text('应用隐藏'), findsNothing);
      expect(calls, isEmpty);
    },
    variant: TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.macOS}),
  );
}
