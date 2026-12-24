import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/accounts/account_details.dart';
import 'package:keyfolio/accounts/account_editor.dart';
import 'package:keyfolio/main.dart';
import 'package:keyfolio/plugins/ai_assistant.dart';
import 'package:keyfolio/plugins/ai_record_page.dart';
import 'package:keyfolio/plugins/ai_tools.dart';
import 'package:keyfolio/ui/settings.dart';
import 'package:keyfolio/ui/library.dart';
import 'package:keyfolio/vault/vault.dart';

class _Session extends VaultController {
  static const _platform = VaultPlatform(id: 'p', name: '测试平台');
  @override
  bool unlocked = true;
  String identity = 'synthetic-vault';
  @override
  String? get navigationVaultId => unlocked ? identity : null;
  @override
  bool get hasVault => true;
  @override
  bool get initialized => true;
  @override
  Directory get localDirectory => throw UnsupportedError('测试不启用个人文件');
  @override
  Future<void> initialize() async {}
  @override
  List<VaultPlatform> get platforms => unlocked ? [_platform] : [];
  final records = List.generate(
    30,
    (i) => VaultAccount(
      id: 'account-$i',
      platformId: 'p',
      platform: '测试平台',
      label: '合成账户 $i',
      username: '登录名$i',
      password: 'stored-example',
      notes: List.generate(60, (n) => '测试备注 $n').join('\n'),
    ),
  );
  @override
  List<VaultAccount> get accounts => unlocked ? records : [];
  @override
  void lock() {
    unlocked = false;
    notifyListeners();
  }

  @override
  Future<void> unlock(String password) async {
    unlocked = true;
    notifyListeners();
  }

  VaultEditorDraft? fixture;
  int seals = 0, opens = 0, saves = 0;
  @override
  Future<String> sealEditorDraft(VaultEditorDraft draft) async {
    expect(unlocked, isTrue);
    fixture = draft;
    seals++;
    return 'synthetic-fixture-$seals';
  }

  @override
  Future<VaultEditorDraft> openEditorDraft(String sealed) async {
    expect(unlocked, isTrue);
    expect(sealed, 'synthetic-fixture-$seals');
    opens++;
    return fixture!;
  }

  @override
  Future<void> saveAccount(
    VaultAccount account, {
    VaultAccount? baseline,
    void Function(VaultAccount)? onConflictCopy,
  }) async {
    saves++;
    records.removeWhere((a) => a.id == account.id);
    records.add(account);
    notifyListeners();
  }
}

Future<void> _pump(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
  await t.pump();
}

class _LoginSession extends _Session {
  @override
  List<VaultPlatform> get platforms => unlocked
      ? [...super.platforms, const VaultPlatform(id: 'google', name: 'Google')]
      : [];

  _LoginSession() {
    records
      ..clear()
      ..addAll(const [
        VaultAccount(
          id: 'consumer',
          platformId: 'p',
          platform: '测试平台',
          label: '工作区',
          loginAccountId: 'google-b',
          assets: [VaultAsset(id: 'plan', name: '团队会员')],
        ),
        VaultAccount(
          id: 'google-a',
          platformId: 'google',
          platform: 'Google',
          label: 'A',
          password: 'other-secret',
        ),
        VaultAccount(
          id: 'google-b',
          platformId: 'google',
          platform: 'Google',
          label: 'B',
          username: 'b@example.test',
          password: 'provider-secret',
        ),
      ]);
  }
}

class _NavigationSession extends _Session {
  Map<String, dynamic>? saved;
  @override
  Future<void> persistNavigation(Map<String, dynamic> state) async {
    saved = state;
  }

  @override
  Future<Map<String, dynamic>?> consumeNavigation() async {
    final value = saved;
    saved = null;
    return value;
  }
}

class _AiSession extends _Session {
  @override
  Future<AiProviderConfig?> aiProviderConfig() async => null;
  @override
  Future<QiniuBackupConfig?> qiniuConfig() async => null;
}

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.tap(f);
  await _pump(t);
}

Future<void> _start(WidgetTester t, _Session v, bool wide) async {
  t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = Size(wide ? 1020 : 390, wide ? 680 : 844);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.view.resetPhysicalSize);
  final messenger = t.binding.defaultBinaryMessenger;
  for (final name in ['vault/lifecycle', 'vault/apple', 'vault/accounts']) {
    final c = MethodChannel(name);
    messenger.setMockMethodCallHandler(
      c,
      (call) async => call.method == 'isBackground' ? false : null,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(c, null));
  }
  await t.pumpWidget(KeyfolioApp(vault: v));
  await t.pumpAndSettle();
}

Future<void> _leave(
  WidgetTester t,
  _Session v, {
  bool changeVault = false,
}) async {
  t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  await t.pump();
  t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
  await t.pump();
  expect(v.unlocked, isFalse);
  if (changeVault) v.identity = 'another-synthetic-vault';
  t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  await t.pump();
  t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await _pump(t);
  expect(find.text('解锁保险箱'), findsOneWidget);
  expect(find.byType(AccountEditor, skipOffstage: false), findsNothing);
  expect(find.byType(AccountDetails, skipOffstage: false), findsNothing);
}

Future<void> _return(WidgetTester t) async {
  final field = find.widgetWithText(TextField, '主密码');
  await t.enterText(field, 'synthetic-password');
  await _tap(t, find.widgetWithText(FilledButton, '解锁'));
}

Finder _key(String id) => find.byKey(ValueKey(id));

Future<void> _swipeBack(WidgetTester t, {double y = 365}) async {
  await t.timedDragFrom(
    Offset(3, y),
    const Offset(290, 3),
    const Duration(milliseconds: 320),
  );
  await _pump(t);
}

void _expectMaskedProvider(WidgetTester t) {
  expect(
    t.widget<AccountDetails>(find.byType(AccountDetails)).account.id,
    'google-b',
  );
  expect(find.text('provider-secret'), findsNothing);
  expect(find.text('********'), findsOneWidget);
}

void main() {
  final iphone = TargetPlatformVariant.only(TargetPlatform.iOS);
  final apple = TargetPlatformVariant({
    TargetPlatform.iOS,
    TargetPlatform.macOS,
  });

  testWidgets('旧版本导航只恢复原账户，锁定后不再保存已移除的聊天状态', (t) async {
    final v = _NavigationSession()
      ..saved = {
        'page': 0,
        'platform': 'p',
        'account': 'account-1',
        'chat': {'account': 'old', 'peer': 'old', 'draft': '旧版草稿'},
      };
    await _start(t, v, defaultTargetPlatform == TargetPlatform.macOS);
    final details = find.byType(AccountDetails);
    expect(t.widget<AccountDetails>(details).account.id, 'account-1');
    expect(find.text('旧版草稿', skipOffstage: false), findsNothing);
    expect(find.text('聊天'), findsNothing);
    await _leave(t, v);
    expect(v.saved!['account'], 'account-1');
    expect(v.saved!.containsKey('chat'), isFalse);
  }, variant: apple);

  testWidgets('资产搜索详情锁屏后回到同一资产，返回保留筛选', (t) async {
    const privacy = MethodChannel('vault/app-privacy');
    final menuState = Completer<Map<String, Object>>();
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(privacy, (call) async {
      if (call.method == 'menuState') return menuState.future;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(privacy, null));
    final v = _NavigationSession();
    v.records[0] = const VaultAccount(
      id: 'target',
      platformId: 'p',
      platform: '测试平台',
      label: '工作账户',
      assets: [
        VaultAsset(id: 'x', name: '主机', notes: '192.0.2.24'),
        VaultAsset(id: 'y', name: '另一台'),
      ],
    );
    await _start(t, v, defaultTargetPlatform == TargetPlatform.macOS);
    await t.enterText(find.byType(TextField), '192.0.2');
    // The user typed before iOS returned the first-run menu settings.
    menuState.complete({'visible': false, 'needsSetup': true});
    await _pump(t);
    await _tap(t, find.text('主机'));
    await _leave(t, v);
    expect(v.saved!['filters'], {'0': '192.0.2'});
    expect(find.textContaining('192.0.2'), findsNothing);
    await _return(t);
    expect(t.widget<AccountDetails>(find.byType(AccountDetails)).assetId, 'x');
    expect(find.text('另一台'), findsNothing);
    await _tap(t, find.byType(BackButton));
    expect(
      t.widget<TextField>(find.byType(TextField)).controller!.text,
      '192.0.2',
    );
    expect(find.text('主机'), findsOneWidget);
  }, variant: apple);
  testWidgets('安全与恢复的回收站标签在锁定后保留，可返回设置', (t) async {
    final v = _NavigationSession();
    await _start(t, v, false);
    await _tap(t, find.widgetWithText(NavigationDestination, '设置'));
    await _tap(t, find.text('安全与恢复'));
    await _tap(t, find.text('回收站'));
    await _leave(t, v);
    await _return(t);
    final tab = t.element(find.byType(TabBar));
    expect(DefaultTabController.of(tab).index, 1);
    await _tap(t, find.byType(BackButton));
    expect(find.byType(VaultSettings), findsOneWidget);
  }, variant: iphone);

  testWidgets('跨平台登录进入准确的账户，锁定后保持返回路径，并保护被引用的账户', (t) async {
    final v = _LoginSession();
    await _start(t, v, defaultTargetPlatform == TargetPlatform.macOS);
    final search = find.byType(TextField);
    await t.enterText(search, 'provider-secret');
    await _pump(t);
    expect(find.text('测试平台'), findsNothing);
    expect(find.text('Google'), findsNothing);
    await t.enterText(search, 'b@example.test');
    await _pump(t);
    await _tap(t, find.text('测试平台'));
    await _tap(t, find.text('工作区'));
    expect(find.text('团队会员'), findsOneWidget);
    expect(find.text('使用 Google 登录'), findsOneWidget);
    expect(find.text('B · b@example.test'), findsOneWidget);
    expect(find.text('provider-secret'), findsNothing);
    expect(find.text('未设置'), findsNothing);
    await _tap(t, _key('linked-account-google-b'));
    _expectMaskedProvider(t);
    expect(find.text('other-secret'), findsNothing);
    expect(find.byTooltip('复制密码'), findsOneWidget);
    expect(find.text('使用此账户登录的平台'), findsOneWidget);
    await _tap(t, find.byTooltip('更多操作'));
    await _tap(t, find.text('删除账户'));
    expect(find.text('此账户仍用于其他平台登录'), findsOneWidget);
    await _tap(t, find.text('知道了'));
    await _leave(t, v);
    expect(find.text('provider-secret', skipOffstage: false), findsNothing);
    await _return(t);
    _expectMaskedProvider(t);
    await _tap(t, find.byType(BackButton));
    expect(find.text('团队会员'), findsOneWidget);
    await _tap(t, _key('linked-account-google-b'));
    await _tap(t, _key('linked-account-consumer'));
    await _tap(t, find.byType(BackButton));
    expect(t.widget<VaultLibrary>(find.byType(VaultLibrary)).platform?.id, 'p');
  }, variant: apple);

  testWidgets('新建账户只选 Google 的 B 即可保存，无需重复填写登录名密码', (t) async {
    final v = _LoginSession();
    v.records.removeWhere((a) => a.id == 'consumer');
    await _start(t, v, false);
    await _tap(t, find.text('测试平台'));
    await _tap(t, _key('add-account'));
    await _tap(t, find.text('关联登录账户'));
    await _tap(t, find.text('B · b@example.test'));
    await _tap(t, _key('account-save'));
    expect(v.saves, 1);
    final linked = v.accounts.singleWhere((a) => a.platformId == 'p');
    expect(linked.loginAccountId, 'google-b');
    expect(linked.password, isEmpty);
    expect(linked.username, isEmpty);
    expect(find.textContaining('使用 Google 登录'), findsOneWidget);
    await _tap(t, find.text('B'));
    expect(find.text('未命名账户'), findsNothing);
    await _tap(t, find.byTooltip('更多操作'));
    await _tap(t, find.text('删除账户'));
    expect(find.textContaining('不会删除用于登录的 Google 账户'), findsOneWidget);
    await _tap(t, find.text('取消'));
    await _tap(t, _key('linked-account-google-b'));
    _expectMaskedProvider(t);
  }, variant: iphone);

  testWidgets('同步后登录账户暂缺，提示修复且不自动选中同平台的另一个账户', (t) async {
    final v = _LoginSession();
    v.records.removeWhere((a) => a.id == 'google-b');
    await _start(t, v, false);
    await _tap(t, find.text('测试平台'));
    await _tap(t, find.text('工作区'));
    expect(find.text('other-secret'), findsNothing);
    expect(find.text('团队会员'), findsOneWidget);
    await _tap(t, find.text('关联登录账户不可用'));
    expect(find.byType(AccountEditor), findsOneWidget);
    expect(find.text('关联的登录账户已失效'), findsOneWidget);
  }, variant: iphone);

  testWidgets('设置里的 AI 插件按稳定 ID 打开第二项同名资产，返回可继续会话，后台锁定会撤销会话', (t) async {
    final v = _AiSession();
    v.records.add(
      const VaultAccount(
        id: 'duplicate-holder',
        platformId: 'p',
        platform: '测试平台',
        label: '家庭账户',
        assets: [
          VaultAsset(id: 'asset-a', name: '会员卡', notes: '第一项备注'),
          VaultAsset(id: 'asset-b', name: '会员卡', notes: '第二项备注'),
        ],
      ),
    );
    await _start(t, v, defaultTargetPlatform == TargetPlatform.macOS);
    await _tap(t, find.text('设置'));
    expect(find.text('插件'), findsOneWidget);
    Future<void> openPlugin() async {
      final entry = find.widgetWithText(ListTile, 'AI 助手');
      await t.ensureVisible(entry);
      await t.pumpAndSettle();
      await t.tap(entry.hitTestable());
      await t.pumpAndSettle();
    }

    await openPlugin();
    final page = t.widget<AiAssistantPage>(find.byType(AiAssistantPage));
    expect(page.active(), isTrue);
    final draft = find.widgetWithText(TextField, '给 AI 助手发消息');
    await t.enterText(draft, '查完我还想继续问');
    final assistantContext = t.element(draft);
    final tools = AiVaultTools(
      v,
      active: page.active,
      confirm: (_) async => false,
    );
    final matches = await tools.run('search_records', {
      'kind': 'asset',
      'query': '会员卡',
    });
    expect(matches.targets.map((e) => e.id), ['asset-a', 'asset-b']);
    final second = matches.targets[1];
    page.onOpen(assistantContext, second);
    await t.pumpAndSettle();
    expect(find.byType(AiRecordPage), findsOneWidget);
    expect(find.text('资产详情'), findsOneWidget);
    expect(find.text('测试平台 · 家庭账户'), findsOneWidget);
    expect(find.text('第二项备注'), findsOneWidget);
    expect(find.text('第一项备注'), findsNothing);
    await t.tap(
      find
          .descendant(
            of: find.byType(AiRecordPage),
            matching: find.byType(BackButton),
          )
          .hitTestable(),
    );
    await t.pumpAndSettle();
    expect(t.widget<TextField>(draft).controller!.text, '查完我还想继续问');
    await _tap(t, find.byTooltip('模型设置'));
    expect(find.byType(AlertDialog), findsOneWidget);

    await _leave(t, v);
    expect(page.active(), isFalse);
    expect(find.byType(AiAssistantPage, skipOffstage: false), findsNothing);
    expect(find.byType(AlertDialog, skipOffstage: false), findsNothing);
    await _return(t);
    expect(find.byType(VaultSettings), findsOneWidget);
    expect(page.active(), isFalse);
    page.onOpen(assistantContext, second);
    await _pump(t);
    expect(find.byType(AiRecordPage, skipOffstage: false), findsNothing);
    await openPlugin();
    expect(t.widget<TextField>(draft).controller!.text, isEmpty);
    await t.pumpWidget(const SizedBox.shrink());
  }, variant: apple);

  testWidgets('桌面小组件冷启动仍需解锁，解锁后只打开一次到期清单', (t) async {
    final v = _Session()..unlocked = false;
    const c = MethodChannel('vault/expiry-widget-link');
    var pending = true;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(c, (call) async {
      expect(call.method, 'takeRequest');
      final value = pending;
      pending = false;
      return value;
    });
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(c, null),
    );
    await _start(t, v, false);
    expect(find.text('解锁保险箱'), findsOneWidget);
    expect(find.byType(VaultLibrary), findsNothing);
    await _return(t);
    expect(t.widget<VaultLibrary>(find.byType(VaultLibrary)).expiries, true);
    await _tap(t, find.text('我的平台').last);
    expect(t.widget<VaultLibrary>(find.byType(VaultLibrary)).expiries, false);
    await t.pumpWidget(const SizedBox.shrink());
  }, variant: iphone);

  testWidgets('编辑中从小组件查看到期清单，返回仍有未保存的草稿', (t) async {
    final v = _Session();
    var pending = false;
    const c = MethodChannel('vault/expiry-widget-link');
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(c, (call) async {
      final value = pending;
      pending = false;
      return value;
    });
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(c, null),
    );
    await _start(t, v, false);
    await _tap(t, find.text('测试平台'));
    await _tap(t, find.text('添加账户'));
    final field = find.descendant(
      of: _key('account-label'),
      matching: find.byType(EditableText),
    );
    await t.enterText(field, '未提交小组件草稿');
    pending = true;
    await t.binding.defaultBinaryMessenger.handlePlatformMessage(
      c.name,
      c.codec.encodeMethodCall(const MethodCall('openRequested')),
      null,
    );
    await t.pumpAndSettle();
    expect(t.widget<VaultLibrary>(find.byType(VaultLibrary)).expiries, true);
    await _tap(t, find.byType(BackButton));
    expect(t.widget<EditableText>(field).controller.text, '未提交小组件草稿');
    expect(v.saves, 0);
    await t.pumpWidget(const SizedBox.shrink());
  }, variant: iphone);
  testWidgets('iPhone 左边缘右滑逐级退出编辑、账户详情和平台', (t) async {
    final v = _Session();
    await _start(t, v, false);
    await _tap(t, find.text('测试平台'));
    await _tap(t, find.text('合成账户 0'));
    await _tap(t, find.byTooltip('编辑账户'));
    await t.enterText(_key('account-label'), '离开此次编辑');
    await _swipeBack(t, y: t.getCenter(_key('account-label')).dy);
    expect(find.byType(AccountDetails), findsOneWidget);
    expect(find.byType(AccountEditor), findsNothing);
    expect(v.saves, 0);
    expect(v.records.first.label, '合成账户 0');

    await _swipeBack(t);
    expect(find.byType(AccountDetails), findsNothing);
    expect(t.widget<VaultLibrary>(find.byType(VaultLibrary)).platform?.id, 'p');
    await _swipeBack(t);
    expect(t.widget<VaultLibrary>(find.byType(VaultLibrary)).platform, isNull);
    expect(find.text('添加平台'), findsOneWidget);
  }, variant: iphone);

  testWidgets('iPhone 在账户列表再次点底部「我的平台」回到平台列表', (t) async {
    await _start(t, _Session(), false);
    final tab = find.widgetWithText(NavigationDestination, '我的平台');
    final platform = find.text('测试平台');

    await _tap(t, platform);
    expect(find.text('合成账户 0'), findsOneWidget);
    await _tap(t, tab);
    expect(_key('add-platform'), findsOneWidget);
    expect(find.text('合成账户 0'), findsNothing);

    final search = find.widgetWithText(TextField, '搜索平台、账户或资产');
    await t.enterText(search, '测试');
    await _tap(t, tab);
    expect(t.widget<TextField>(search).controller!.text, '测试');
    await _tap(t, platform);
    expect(find.text('合成账户 0'), findsOneWidget);
    await _tap(t, platform);
    expect(find.text('合成账户 0'), findsNothing);
    expect(t.widget<TextField>(search).controller!.text, '测试');
    expect(_key('add-platform'), findsOneWidget);
  }, variant: iphone);

  testWidgets('iPhone 在平台内新建账户，右滑回到同一平台的列表', (t) async {
    final v = _Session();
    await _start(t, v, false);
    await _tap(t, find.text('测试平台'));
    await _tap(t, _key('add-account'));
    expect(find.byType(AccountEditor), findsOneWidget);
    await _swipeBack(t);
    expect(find.byType(AccountEditor), findsNothing);
    expect(find.byType(AccountDetails), findsNothing);
    expect(t.widget<VaultLibrary>(find.byType(VaultLibrary)).platform?.id, 'p');
    expect(v.saves, 0);
  }, variant: iphone);

  testWidgets('iPhone 详情页中部横滑、边缘短拖和边缘纵向滚动保留当前账户', (t) async {
    final v = _Session();
    await _start(t, v, false);
    await _tap(t, find.text('测试平台'));
    await _tap(t, find.text('合成账户 0'));
    for (final (start, distance) in const [
      (Offset(110, 365), Offset(240, 0)),
      (Offset(3, 365), Offset(16, 0)),
      (Offset(3, 365), Offset(5, -125)),
    ]) {
      await t.timedDragFrom(start, distance, const Duration(milliseconds: 370));
      await _pump(t);
      expect(find.byType(AccountDetails), findsOneWidget);
    }
    await _swipeBack(t);
    expect(t.widget<VaultLibrary>(find.byType(VaultLibrary)).platform?.id, 'p');
  }, variant: iphone);

  testWidgets('iPhone 从到期清单打开账户，边缘右滑返回到期清单，各标签首页保持原地', (t) async {
    final v = _Session();
    v.records.add(
      VaultAccount(
        id: 'expiring',
        platformId: 'p',
        platform: '测试平台',
        label: '即将到期的账户',
        expiresAt: DateTime(2032, 5, 1),
      ),
    );
    await _start(t, v, false);
    for (final (i, label) in ['我的平台', '到期清单', '备忘录', '设置'].indexed) {
      final tab = find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text(label),
      );
      await _tap(t, tab);
      if (i == 1) {
        await _tap(t, find.text('即将到期的账户'));
        expect(find.byType(AccountDetails), findsOneWidget);
        await _swipeBack(t);
        expect(
          t.widget<VaultLibrary>(find.byType(VaultLibrary)).expiries,
          isTrue,
        );
        expect(find.text('即将到期的账户'), findsOneWidget);
      }
      await _swipeBack(t);
      expect(
        t.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        i,
      );
    }
  }, variant: iphone);

  testWidgets('锁定期间移除详情，解锁后恢复密码遮挡和滚动位置', (t) async {
    final v = _Session();
    await _start(t, v, false);
    await _tap(t, find.text('测试平台'));
    ScrollController list() =>
        t.widget<CustomScrollView>(find.byType(CustomScrollView)).controller!;
    list().jumpTo(250);
    await t.pump();
    await _leave(t, v);
    await _return(t);
    expect(list().offset, closeTo(250, 1));
    list().jumpTo(0);
    await t.pump();
    expect(find.text('添加账户'), findsOneWidget);
    await _tap(t, find.text('合成账户 0'));
    expect(find.byTooltip('显示密码'), findsOneWidget);
    expect(find.text('stored-example'), findsNothing);
    expect(find.text('********'), findsOneWidget);
    await _tap(t, find.byTooltip('显示密码'));
    expect(find.text('stored-example'), findsOneWidget);
    ScrollController details() => t
        .widget<ListView>(
          find.descendant(
            of: find.byType(AccountDetails),
            matching: find.byType(ListView),
          ),
        )
        .controller!;
    details().jumpTo(170);
    await t.pump();
    await _leave(t, v);
    for (final secret in ['合成账户 0', 'stored-example', '登录名0']) {
      expect(find.text(secret, skipOffstage: false), findsNothing);
    }
    await _return(t);
    expect(find.byType(AccountDetails), findsOneWidget);
    expect(details().offset, closeTo(170, 1));
    expect(find.byTooltip('显示密码'), findsOneWidget);
    expect(find.text('stored-example'), findsNothing);
    expect(find.text('********'), findsOneWidget);
    await _tap(t, find.byType(BackButton));
    expect(t.widget<VaultLibrary>(find.byType(VaultLibrary)).platform?.id, 'p');
  });

  testWidgets('宽屏编辑器恢复未提交的资产、密码、展开状态和滚动位置，直到显式保存才更新账户', (t) async {
    final v = _Session();
    await _start(t, v, true);
    await _tap(t, find.text('测试平台'));
    await _tap(t, find.text('合成账户 1'));
    await _tap(t, find.byTooltip('编辑账户'));
    await t.enterText(_key('account-password'), 'edited-example');
    await _tap(t, find.byTooltip('显示密码'));
    expect(find.byTooltip('隐藏密码'), findsOneWidget);
    await _tap(t, _key('account-add-asset'));
    final asset = find.widgetWithText(TextFormField, '资产名称');
    await t.ensureVisible(asset);
    await t.enterText(asset, '  未保存测试资产  ');
    final assetNotes = find.widgetWithText(TextFormField, '资产备注');
    await t.ensureVisible(assetNotes);
    await t.enterText(assetNotes, '临时资产备注');
    FocusManager.instance.primaryFocus?.unfocus();
    await _pump(t);
    ScrollController editor() => t
        .widget<SingleChildScrollView>(
          find
              .descendant(
                of: find.byType(AccountEditor),
                matching: find.byWidgetPredicate(
                  (w) => w is SingleChildScrollView && w.controller != null,
                ),
              )
              .first,
        )
        .controller!;
    editor().jumpTo(420);
    await t.pump();
    await _leave(t, v);
    expect(v.saves, 0);
    expect(v.seals, 1);
    expect(v.opens, 0);
    expect(v.records[1].password, 'stored-example');
    expect(v.records[1].assets, isEmpty);
    expect(find.text('  未保存测试资产  ', skipOffstage: false), findsNothing);
    await _return(t);
    expect(v.opens, 1);
    expect(find.byType(AccountEditor), findsOneWidget);
    expect(editor().offset, closeTo(420, 1));
    expect(
      t.widget<TextFormField>(asset).controller?.text ??
          t.widget<TextFormField>(asset).initialValue,
      '  未保存测试资产  ',
    );
    expect(
      t.widget<TextFormField>(assetNotes).controller?.text ??
          t.widget<TextFormField>(assetNotes).initialValue,
      '临时资产备注',
    );
    expect(
      t.widget<TextFormField>(_key('account-password')).controller!.text,
      'edited-example',
    );
    expect(find.byTooltip('显示密码'), findsOneWidget);
    await _tap(t, _key('account-save'));
    expect(v.saves, 1);
    final updated = v.records.singleWhere((a) => a.id == 'account-1');
    expect(updated.password, 'edited-example');
    expect(updated.assets.single.name, '未保存测试资产');
    expect(updated.assets.single.notes, '临时资产备注');
    expect(find.byType(AccountDetails), findsOneWidget);
  });

  testWidgets('新增账户可恢复未完成的验证码配置，更换保险箱时不会打开旧草稿', (t) async {
    final v = _Session();
    await _start(t, v, false);
    await _tap(t, find.text('测试平台'));
    await _tap(t, _key('add-account'));
    await t.enterText(_key('account-label'), '未保存的新账户');
    await _tap(t, _key('account-add-totp'));
    final seed = find.widgetWithText(TextField, '设置密钥或 otpauth 链接');
    await t.ensureVisible(seed);
    await t.enterText(seed, 'incomplete-test-input');
    await _leave(t, v);
    expect(v.saves, 0);
    expect(v.fixture?.baseline, isNull);
    await _return(t);
    expect(find.byType(AccountEditor), findsOneWidget);
    expect(v.opens, 1);
    expect(t.widget<TextField>(seed).controller!.text, 'incomplete-test-input');
    expect(find.text('确认密钥'), findsOneWidget);
    final id = v.fixture!.account.id;
    await _leave(t, v, changeVault: true);
    await _return(t);
    expect(find.byType(AccountEditor), findsNothing);
    expect(v.opens, 1);
    expect(find.text('未保存的新账户', skipOffstage: false), findsNothing);
    expect(v.records.any((a) => a.id == id), isFalse);
  });

  testWidgets('设置页回到原滚动位置，替换保险箱后退出旧设置并清除位置', (t) async {
    final v = _Session();
    await _start(t, v, true);
    await _tap(t, find.text('设置'));
    ScrollController settings() => t
        .widget<ListView>(
          find.ancestor(
            of: find.byType(VaultSettings),
            matching: find.byType(ListView),
          ),
        )
        .controller!;
    final scrollOffset = settings().position.maxScrollExtent / 2;
    expect(scrollOffset, greaterThan(0));
    settings().jumpTo(scrollOffset);
    await t.pump();
    await _leave(t, v);
    expect(find.byType(VaultSettings, skipOffstage: false), findsNothing);
    await _return(t);
    expect(find.byType(VaultSettings), findsOneWidget);
    expect(settings().offset, closeTo(scrollOffset, 1));
    await _leave(t, v, changeVault: true);
    await _return(t);
    expect(find.byType(VaultSettings), findsNothing);
    await _tap(t, find.text('设置'));
    expect(settings().offset, closeTo(0, 1));
  });
}
