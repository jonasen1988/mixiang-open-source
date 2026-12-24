import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/main.dart';
import 'package:keyfolio/plugins/app_privacy.dart';
import 'package:keyfolio/plugins/qiniu_backup.dart';
import 'package:keyfolio/ui/home.dart';
import 'package:keyfolio/ui/settings.dart';
import 'package:keyfolio/vault/vault.dart';

const _withoutFamilyControls = bool.fromEnvironment(
  'MIXIANG_WITHOUT_FAMILY_CONTROLS',
);
const _privacyCode = 'Demo-Menu-01';

class _LockVault extends VaultController {
  _LockVault({this.biometricEnabled = false, this.empty = false});
  final bool empty;
  @override
  final bool biometricEnabled;
  @override
  bool unlocked = true;
  @override
  bool get initialized => true;
  @override
  bool get hasVault => true;
  @override
  List<VaultPlatform> get platforms => unlocked && !empty
      ? [const VaultPlatform(id: 'platform', name: '测试平台')]
      : [];
  @override
  Directory get localDirectory =>
      preferenceDirectory ?? (throw UnsupportedError('测试中关闭本机偏好存储'));
  Directory? preferenceDirectory;
  @override
  Future<void> initialize() async {}

  final events = <String>[];
  int _generation = 0;
  Completer<bool>? prompt;
  Completer<void>? writing;
  @override
  final List<VaultNote> notes = [];

  @override
  void lock() {
    _generation++;
    events.add('lock');
    unlocked = false;
    notifyListeners();
  }

  @override
  Future<void> unlockBiometric() async {
    final generation = _generation;
    events.add('prompt');
    final request = Completer<bool>();
    prompt = request;
    if (!await request.future) {
      throw const VaultException('已取消生物识别。', code: 'cancelled');
    }
    if (generation != _generation) throw const VaultException('保险箱会话已结束。');
    unlocked = true;
    notifyListeners();
  }

  @override
  Future<void> unlock(String password) async {
    events.add('password');
    unlocked = true;
    notifyListeners();
  }

  @override
  Future<VaultNote> saveNote(VaultNote note, {VaultNote? baseline}) async {
    events.add('writing');
    await writing?.future;
    notes.removeWhere((n) => n.id == note.id);
    notes.add(note);
    events.add('saved');
    notifyListeners();
    return note;
  }
}

class _MenuVault extends _LockVault {
  @override
  String? get navigationVaultId => unlocked ? 'vault-on-this-phone' : null;
}

Future<void> _start(
  WidgetTester t,
  _LockVault vault, {
  bool macInitiallyHidden = false,
  bool? iosSceneInitiallyHidden,
  AppLifecycleState? initialLifecycle = AppLifecycleState.resumed,
}) async {
  const channel = MethodChannel('vault/lifecycle');
  final messenger = t.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    channel,
    (call) async => switch (call.method) {
      'isBackground' => macInitiallyHidden,
      'isSceneBackground' => iosSceneInitiallyHidden,
      _ => null,
    },
  );
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  if (initialLifecycle == null) {
    t.binding.resetInternalState();
  } else {
    t.binding.handleAppLifecycleStateChanged(initialLifecycle);
  }
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(390, 844);
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(KeyfolioApp(vault: vault));
  if (vault.unlocked) {
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('add-platform')), findsOneWidget);
  } else {
    await _foregroundTime(t);
  }
}

Future<void> _lifecycle(WidgetTester t, AppLifecycleState state) async {
  t.binding.handleAppLifecycleStateChanged(state);
  await t.pump();
}

Future<void> _macEvent(WidgetTester t, String event) async {
  const channel = MethodChannel('vault/lifecycle');
  await t.binding.defaultBinaryMessenger.handlePlatformMessage(
    channel.name,
    channel.codec.encodeMethodCall(MethodCall(event)),
    null,
  );
  await t.pump();
}

Future<void> _foregroundTime(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 800));
  await t.pump();
}

Future<void> _prepareDraft(WidgetTester t, _LockVault v) async {
  await t.tap(find.text('备忘录'));
  await t.pumpAndSettle();
  await t.tap(find.byKey(const ValueKey('note-new')));
  await t.pumpAndSettle();
  final body = find.descendant(
    of: find.byKey(const ValueKey('note-body')),
    matching: find.byType(TextField),
  );
  await t.enterText(body, '仅用于测试的未保存草稿');
  v.writing = Completer<void>();
}

Future<void> _turnOffAutoLock(WidgetTester t, _LockVault vault) async {
  final dir = Directory.systemTemp.createTempSync('vault-gate-lock-pref-');
  addTearDown(() => dir.deleteSync(recursive: true));
  vault.preferenceDirectory = dir;
  final toggle = t.widget<VaultHome>(find.byType(VaultHome)).onToggleAutoLock!;
  await t.runAsync(() => toggle(false));
  await t.pump();
  expect(t.widget<VaultHome>(find.byType(VaultHome)).autoLockEnabled, false);
}

List<MethodCall> _mockPrivacy(
  WidgetTester t, [
  FutureOr<bool> Function(String)? reveal,
]) {
  const channel = MethodChannel('vault/app-privacy');
  final calls = <MethodCall>[];
  final messenger = t.binding.defaultBinaryMessenger;
  String code = _privacyCode;
  String? vaultId, remembered;
  messenger.setMockMethodCallHandler(channel, (call) async {
    if (_withoutFamilyControls) {
      calls.add(call); // Count even menuState on startup in this build.
      return null;
    }
    if (call.method == 'menuState') {
      vaultId = call.arguments as String?;
      return {
        'visible': remembered != null && remembered == vaultId,
        'customLength': code.length,
      };
    }
    calls.add(call);
    if (call.method == 'revealMenu') {
      final candidate = call.arguments as String;
      return reveal == null ? candidate == code : await reveal(candidate);
    }
    if (call.method == 'changeMenuPassword') {
      final args = call.arguments as Map;
      if (args['current'] != code) {
        throw PlatformException(code: 'invalid', message: '当前开启密码不正确。');
      }
      code = args['next'] as String;
      return true;
    }
    if (call.method == 'setMenuAutoHide') {
      remembered = call.arguments == true ? null : vaultId;
    }
    if (call.method == 'concealMenu' || call.method == 'dismiss') return null;
    return {
      'autoHide': remembered == null || remembered != vaultId,
      'supported': true,
      'enabled': false,
      'authorized': false,
      'hidden': false,
      'count': 0,
    };
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  return calls;
}

Future<void> _search(WidgetTester t, String query) async {
  await t.enterText(find.byType(TextField), query);
  await t.pump();
  await t.pump(const Duration(milliseconds: 500));
  await t.pumpAndSettle();
}

Future<void> _tab(WidgetTester t, String label) async {
  await t.tap(find.widgetWithText(NavigationDestination, label));
  await t.pumpAndSettle();
}

Future<void> _openPrivacySettings(WidgetTester t) async {
  await _tab(t, '设置');
  expect(find.text('插件'), findsOneWidget);
  expect(find.text('七牛云备份'), findsOneWidget);
  final entry = find.text('应用隐藏');
  await t.ensureVisible(entry);
  await t.pumpAndSettle();
  await t.tap(entry);
  await t.pumpAndSettle();
  expect(find.byType(AppPrivacyPage), findsOneWidget);
}

void main() {
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);
  final mac = TargetPlatformVariant.only(TargetPlatform.macOS);

  testWidgets('iPhone 搜索可收起键盘，首页和设置不显示聊天，保留备份与 AI 插件', (t) async {
    _mockPrivacy(t);
    await _start(t, _LockVault());
    expect(find.byTooltip('聊天'), findsNothing);
    await _search(t, '测试');
    t.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(t.view.resetViewInsets);
    await t.pumpAndSettle();
    await t.tap(find.text('1 个平台 · 0 个账户'));
    await t.pumpAndSettle();
    expect(t.testTextInput.isVisible, isFalse);
    t.view.resetViewInsets();
    await t.pumpAndSettle();

    await _tab(t, '设置');
    expect(find.byType(VaultSettings), findsOneWidget);
    expect(find.text('AI 助手'), findsOneWidget);
    expect(find.text('七牛云备份'), findsOneWidget);
    expect(find.text('聊天'), findsNothing);
    expect(find.byTooltip('聊天'), findsNothing);
  }, variant: ios);

  testWidgets('Mac 宽窄窗口均保留设置入口，导航和插件中无聊天', (t) async {
    await _start(t, _LockVault());
    expect(find.byTooltip('聊天'), findsNothing);
    for (final size in [const Size(560, 460), const Size(1100, 800)]) {
      t.view.physicalSize = size;
      await t.pumpAndSettle();
      final settings = find.widgetWithText(ListTile, '设置');
      expect(find.text('聊天'), findsNothing);
      await t.tap(settings);
      await t.pumpAndSettle();
      expect(find.byType(VaultSettings), findsOneWidget);
      expect(find.text('聊天'), findsNothing);
      expect(find.text('AI 助手'), findsOneWidget);
      expect(find.text('七牛云备份'), findsOneWidget);
      expect(t.widget<ListTile>(settings).selected, isTrue);
    }
  }, variant: mac);

  testWidgets('iPhone 原生界面遮住 Flutter 时保留设置，真正退到后台时锁定', (t) async {
    final vault = _LockVault();
    await _start(t, vault, iosSceneInitiallyHidden: false);
    await _tab(t, '设置');
    expect(find.byType(VaultSettings), findsOneWidget);

    // A native full-screen camera pauses Flutter without backgrounding UIKit.
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.hidden);
    await _lifecycle(t, AppLifecycleState.paused);
    await _lifecycle(t, AppLifecycleState.hidden);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(vault.events, isEmpty);
    expect(find.byType(VaultSettings), findsOneWidget);

    // Leaving the app while the camera covers Flutter may produce no new
    // Flutter transition. The owning scene still reports the real departure.
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.hidden);
    await _lifecycle(t, AppLifecycleState.paused);
    await _macEvent(t, 'background');
    await _macEvent(t, 'foreground');
    await _lifecycle(t, AppLifecycleState.hidden);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(vault.events, ['lock']);
    expect(find.byType(VaultSettings), findsNothing);
    expect(find.text('解锁保险箱'), findsOneWidget);
  }, variant: ios);

  testWidgets(
    '主搜索验证后首页仍显示平台，应用隐藏入口只出现在设置中',
    (t) async {
      final calls = _mockPrivacy(t);
      await _start(t, _LockVault());
      await _tab(t, '设置');
      expect(find.text('七牛云备份'), findsOneWidget);
      expect(find.text('应用隐藏'), findsNothing);
      await _tab(t, '我的平台');
      await _search(t, '不存在的平台');
      expect(find.text('测试平台'), findsNothing);
      await _search(t, _privacyCode.substring(0, _privacyCode.length - 1));
      await _search(t, '１２３４５６７８９０１２');
      await _search(t, '测试');
      expect(find.text('测试平台'), findsOneWidget);
      expect(calls, isEmpty);
      await _search(t, 'Demo-Menu-02');
      expect(find.text('应用隐藏'), findsNothing);
      await _search(t, _privacyCode);
      if (_withoutFamilyControls ||
          Theme.of(t.element(find.byType(VaultHome))).platform ==
              TargetPlatform.macOS) {
        expect(calls, isEmpty);
        expect(
          t.widget<TextField>(find.byType(TextField)).controller!.text,
          _privacyCode,
        );
        expect(find.text('应用隐藏'), findsNothing);
        await _tab(t, '设置');
        expect(find.text('七牛云备份'), findsOneWidget);
        expect(find.text('AI 助手'), findsOneWidget);
        expect(find.text('聊天'), findsNothing);
        expect(find.byTooltip('聊天'), findsNothing);
        expect(find.text('应用隐藏'), findsNothing);
        expect(calls, isEmpty);
        return;
      }
      expect(calls.map((c) => (c.method, c.arguments)), [
        ('revealMenu', 'Demo-Menu-02'),
        ('revealMenu', _privacyCode),
      ]);
      expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      expect(find.byType(AppPrivacyPage), findsNothing);
      expect(find.text('应用隐藏'), findsNothing);
      expect(find.text('插件'), findsNothing);
      expect(find.text('测试平台'), findsOneWidget);
      await _openPrivacySettings(t);
      expect(calls.map((c) => c.method), [
        'revealMenu',
        'revealMenu',
        'status',
      ]);
    },
    variant: TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.macOS}),
  );

  void privacyTest(String name, WidgetTesterCallback body) {
    testWidgets(name, body, variant: ios, skip: _withoutFamilyControls);
  }

  privacyTest('后台作废尚未收到的口令验证，关闭自动锁定也会收起已打开的插件', (t) async {
    final pending = Completer<bool>();
    var first = true;
    final calls = _mockPrivacy(t, (_) {
      if (!first) return true;
      first = false;
      return pending.future;
    });
    final vault = _LockVault();
    await _start(t, vault);
    await _turnOffAutoLock(t, vault);
    await _search(t, _privacyCode);
    expect(calls.single.method, 'revealMenu');
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.hidden);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.resumed);
    pending.complete(true);
    await t.pumpAndSettle();
    expect(find.text('应用隐藏'), findsNothing);
    await _tab(t, '设置');
    expect(find.text('七牛云备份'), findsOneWidget);
    expect(find.text('应用隐藏'), findsNothing);
    await _tab(t, '我的平台');

    await _search(t, '');
    await _search(t, _privacyCode);
    expect(find.text('应用隐藏'), findsNothing);
    await _openPrivacySettings(t);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.byType(AppPrivacyPage), findsOneWidget);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.hidden);
    await _lifecycle(t, AppLifecycleState.paused);
    await _lifecycle(t, AppLifecycleState.hidden);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(vault.unlocked, isTrue);
    expect(find.byType(AppPrivacyPage), findsNothing);
    expect(find.text('应用隐藏'), findsNothing);
    expect(find.text('七牛云备份'), findsOneWidget);
    expect(calls.map((c) => c.method), isNot(contains('enable')));
  });

  privacyTest('更改开启密码后，搜索只接受新密码，重启后仍按新长度匹配', (t) async {
    final calls = _mockPrivacy(t);
    await _start(t, _MenuVault());
    await _search(t, _privacyCode);
    await _openPrivacySettings(t);
    await t.tap(find.text('修改开启密码'));
    await t.pumpAndSettle();
    final fields = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    final save = find.widgetWithText(FilledButton, '保存');
    const next = 'Sky-72!';
    await t.enterText(fields.at(0), 'wrong');
    await t.enterText(fields.at(1), next);
    await t.enterText(fields.at(2), 'mismatch');
    await t.tap(save);
    await t.pumpAndSettle();
    expect(find.text('两次输入的新开启密码不一致。'), findsOneWidget);
    expect(calls.where((call) => call.method == 'changeMenuPassword'), isEmpty);
    await t.enterText(fields.at(2), next);
    await t.tap(save);
    await t.pumpAndSettle();
    expect(find.text('当前开启密码不正确。'), findsOneWidget);
    await t.enterText(fields.at(0), _privacyCode);
    await t.tap(save);
    await t.pumpAndSettle();
    expect(find.text('开启密码已修改。'), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
    await _start(t, _MenuVault());
    await _search(t, _privacyCode);
    await _search(t, next.toLowerCase());
    await _tab(t, '设置');
    expect(find.text('应用隐藏'), findsNothing);
    await _tab(t, '我的平台');
    await _search(t, next);
    expect(
      t.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    await _openPrivacySettings(t);
    expect(
      calls
          .where((call) => call.method == 'revealMenu')
          .map((call) => call.arguments),
      [_privacyCode, next.toLowerCase(), next],
    );
  });

  privacyTest('iOS 在后台暂停渲染，首帧恢复时按偏好收起菜单', (t) async {
    final vault = _MenuVault();
    _mockPrivacy(t);
    await _start(t, vault, iosSceneInitiallyHidden: false);
    await _turnOffAutoLock(t, vault);
    await _search(t, _privacyCode);
    await _openPrivacySettings(t);
    const channel = MethodChannel('vault/lifecycle');
    for (final event in ['background', 'foreground']) {
      await t.binding.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall(event)),
        null,
      );
    }
    await t.pumpAndSettle();
    expect(vault.unlocked, isTrue);
    expect(find.byType(AppPrivacyPage), findsNothing);
    expect(find.text('应用隐藏'), findsNothing);
  });

  for (final lock in [true, false]) {
    privacyTest('后台自动隐藏可独立开关，保险箱自动锁定为 $lock', (t) async {
      final vault = _MenuVault();
      final calls = _mockPrivacy(t);
      await _start(t, vault, iosSceneInitiallyHidden: false);
      if (!lock) await _turnOffAutoLock(t, vault);
      await _search(t, _privacyCode);
      await _openPrivacySettings(t);
      final toggle = find.widgetWithText(SwitchListTile, '进入后台后自动隐藏菜单');
      expect(t.widget<SwitchListTile>(toggle).value, isTrue);
      await t.tap(toggle);
      await t.pumpAndSettle();
      expect(t.widget<SwitchListTile>(toggle).value, isFalse);
      await t.tap(find.text('修改开启密码'));
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);

      Future<void> roundTrip() async {
        await _macEvent(t, 'background');
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byType(AppPrivacyPage), findsNothing);
        await _macEvent(t, 'foreground');
        await t.pumpAndSettle();
        expect(vault.unlocked, !lock);
        if (lock) {
          expect(find.text('应用隐藏'), findsNothing);
          await vault.unlock('test');
          await t.pumpAndSettle();
        }
      }

      await roundTrip();
      await _openPrivacySettings(t);
      expect(t.widget<SwitchListTile>(toggle).value, isFalse);
      await t.tap(toggle);
      await t.pumpAndSettle();
      await roundTrip();
      await _tab(t, '设置');
      expect(find.text('应用隐藏'), findsNothing);
      expect(calls.where((call) => call.method == 'revealMenu'), hasLength(1));
      expect(
        calls
            .where((call) => call.method == 'setMenuAutoHide')
            .map((call) => call.arguments),
        [false, true],
      );
      expect(
        calls.where(
          (call) => ['disable', 'hide', 'show', 'enable'].contains(call.method),
        ),
        isEmpty,
      );
    });
  }

  for (final (device, variant) in [('iPhone', ios), ('Mac', mac)]) {
    testWidgets('$device 在设置直接打开七牛，离开应用或锁库会关闭备份页', (t) async {
      final calls = _mockPrivacy(t);
      final vault = _LockVault(empty: true);
      await _start(t, vault);
      await _turnOffAutoLock(t, vault);
      expect(find.text('七牛云备份'), findsNothing);
      await _tab(t, '设置');
      final entry = find.text('七牛云备份');
      Future<void> openBackup() async {
        await t.ensureVisible(entry);
        await t.pumpAndSettle();
        await t.tap(entry);
        await t.pumpAndSettle();
        expect(find.byType(QiniuBackupPage), findsOneWidget);
      }

      await openBackup();
      if (device == 'Mac') {
        await _macEvent(t, 'background');
        await _macEvent(t, 'foreground');
      } else {
        await _lifecycle(t, AppLifecycleState.inactive);
        await _lifecycle(t, AppLifecycleState.hidden);
        await _lifecycle(t, AppLifecycleState.inactive);
        await _lifecycle(t, AppLifecycleState.resumed);
      }
      await _foregroundTime(t);
      expect(vault.unlocked, isTrue);
      expect(find.byType(QiniuBackupPage), findsNothing);
      expect(entry, findsOneWidget);
      expect(find.text('应用隐藏'), findsNothing);
      await openBackup();
      vault.lock();
      await t.pumpAndSettle();
      expect(find.byType(QiniuBackupPage), findsNothing);
      expect(entry, findsNothing);
      expect(calls, isEmpty);
      await t.pumpWidget(const SizedBox.shrink());
    }, variant: variant);
  }

  privacyTest('空保险箱可用主搜索解锁设置中的插件，锁库并重新解锁后入口收起', (t) async {
    _mockPrivacy(t);
    final vault = _LockVault(empty: true);
    await _start(t, vault);
    await _search(t, _privacyCode);
    expect(find.text('应用隐藏'), findsNothing);
    await _openPrivacySettings(t);
    await t.pump(const Duration(minutes: 5, seconds: 1));
    await t.pumpAndSettle();
    expect(vault.unlocked, isFalse);
    expect(find.byType(AppPrivacyPage), findsNothing);
    await vault.unlock('test');
    await t.pumpAndSettle();
    expect(find.text('应用隐藏'), findsNothing);
    await _tab(t, '设置');
    expect(find.text('应用隐藏'), findsNothing);
    expect(find.text('七牛云备份'), findsOneWidget);
  });

  for (final entry in [('iPhone', ios), ('Mac', mac)]) {
    testWidgets('${entry.$1} 关闭自动锁定后可闲置、离开再返回，手动锁定仍有效', (t) async {
      final v = _LockVault(biometricEnabled: true);
      await _start(t, v);
      await _turnOffAutoLock(t, v);
      await t.pump(const Duration(minutes: 6));
      if (entry.$1 == 'Mac') {
        await _macEvent(t, 'background');
        await _macEvent(t, 'foreground');
      } else {
        await _lifecycle(t, AppLifecycleState.inactive);
        await _lifecycle(t, AppLifecycleState.hidden);
        await _lifecycle(t, AppLifecycleState.paused);
        await _lifecycle(t, AppLifecycleState.hidden);
        await _lifecycle(t, AppLifecycleState.inactive);
        await _lifecycle(t, AppLifecycleState.resumed);
      }
      await _foregroundTime(t);
      expect(v.events, isEmpty);
      expect(v.unlocked, true);
      expect(find.text('测试平台'), findsOneWidget);
      await t.tap(find.byTooltip('锁定保险箱'));
      await t.pump();
      expect(v.events, ['lock']);
      expect(v.unlocked, false);
      await t.pumpWidget(const SizedBox.shrink());
    }, variant: entry.$2);
  }

  testWidgets('iOS 临时中断返回不锁，进入后台即锁且连续 hidden/paused 只锁一次', (t) async {
    final v = _LockVault();
    await _start(t, v);
    await _lifecycle(t, AppLifecycleState.inactive);
    expect(v.unlocked, isTrue);
    await _lifecycle(t, AppLifecycleState.resumed);
    expect(v.events, isEmpty);
    expect(find.text('测试平台'), findsOneWidget);

    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.hidden);
    expect(v.events, ['lock']);
    expect(v.unlocked, isFalse);
    await _lifecycle(t, AppLifecycleState.paused);
    await _lifecycle(t, AppLifecycleState.hidden);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.resumed);
    await _foregroundTime(t);
    expect(v.events, ['lock']);
    expect(find.text('解锁保险箱'), findsOneWidget);
    expect(find.text('测试平台'), findsNothing);
  }, variant: ios);

  testWidgets('iOS 回到前台发起一次生物识别，系统验证暂时失焦并返回后仍能成功', (t) async {
    final v = _LockVault(biometricEnabled: true);
    await _start(t, v);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.hidden);
    await _lifecycle(t, AppLifecycleState.paused);
    expect(v.events, ['lock']);
    await _lifecycle(t, AppLifecycleState.hidden);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.resumed);
    await _foregroundTime(t);
    expect(v.events, ['lock', 'prompt']);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.resumed);
    await _foregroundTime(t);
    expect(v.events, ['lock', 'prompt']);
    v.prompt!.complete(true);
    await _foregroundTime(t);
    expect(v.unlocked, isTrue);
    expect(find.text('测试平台'), findsOneWidget);
    expect(v.events, ['lock', 'prompt']);
  }, variant: ios);

  testWidgets('iOS 已启用生物识别的冷启动前台只请求一次', (t) async {
    final v = _LockVault(biometricEnabled: true)..unlocked = false;
    await _start(t, v);
    expect(v.events, ['prompt']);
    await _lifecycle(t, AppLifecycleState.inactive);
    v.prompt!.complete(true);
    await t.pump();
    await _lifecycle(t, AppLifecycleState.resumed);
    await _foregroundTime(t);
    expect(v.unlocked, isTrue);
    expect(v.events, ['prompt']);
    expect(find.text('测试平台'), findsOneWidget);
  }, variant: ios);

  testWidgets('iOS 冷启动等待首次可交互前台再发起 Face ID', (t) async {
    final v = _LockVault(biometricEnabled: true)..unlocked = false;
    await _start(t, v, initialLifecycle: null);
    expect(v.events, isEmpty);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _foregroundTime(t);
    expect(v.events, isEmpty);
    await _lifecycle(t, AppLifecycleState.resumed);
    await _foregroundTime(t);
    expect(v.events, ['prompt']);
    v.prompt!.complete(true);
    await _foregroundTime(t);
    expect(v.unlocked, isTrue);
  }, variant: ios);

  testWidgets('系统暂时无法交互时只在下一次激活重试一次', (t) async {
    final v = _LockVault(biometricEnabled: true)..unlocked = false;
    await _start(t, v);
    const interruption = VaultException(
      '系统暂时无法显示验证。',
      code: 'biometric_interrupted',
    );
    v.prompt!.completeError(interruption);
    await _foregroundTime(t);
    expect(v.events, ['prompt']);
    expect(find.text(interruption.message), findsOneWidget);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.resumed);
    await _foregroundTime(t);
    expect(v.events, ['prompt', 'prompt']);
    v.prompt!.completeError(interruption);
    await _foregroundTime(t);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.resumed);
    await _foregroundTime(t);
    expect(v.events, ['prompt', 'prompt']);
    expect(find.widgetWithText(TextField, '主密码'), findsOneWidget);
  }, variant: ios);

  testWidgets('前台恢复先于系统中断回调也能继续验证', (t) async {
    final v = _LockVault(biometricEnabled: true)..unlocked = false;
    await _start(t, v);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.resumed);
    v.prompt!.completeError(
      const VaultException('系统中断了验证。', code: 'biometric_interrupted'),
    );
    await _foregroundTime(t);
    expect(v.events, ['prompt', 'prompt']);
    v.prompt!.complete(true);
    await _foregroundTime(t);
    expect(v.unlocked, isTrue);
  }, variant: ios);

  testWidgets('系统验证期间真的进入后台，迟到的成功回调无法解锁', (t) async {
    final v = _LockVault(biometricEnabled: true)..unlocked = false;
    await _start(t, v);
    expect(v.events, ['prompt']);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.hidden);
    await _lifecycle(t, AppLifecycleState.paused);
    v.prompt!.complete(true);
    await t.pump();
    expect(v.unlocked, isFalse);
    expect(v.events.where((e) => e == 'prompt'), hasLength(1));
    // This interrupted attempt cannot reveal the home screen when it returns.
    await _lifecycle(t, AppLifecycleState.hidden);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.resumed);
    await _foregroundTime(t);
    expect(v.events.where((e) => e == 'prompt'), hasLength(1));
    expect(v.unlocked, isFalse);
    expect(find.text('解锁保险箱'), findsOneWidget);
  }, variant: ios);

  testWidgets('取消系统验证后保持锁定，主密码可用，系统返回信号不会再次弹出', (t) async {
    final v = _LockVault(biometricEnabled: true);
    await _start(t, v);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.hidden);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.resumed);
    await _foregroundTime(t);
    expect(v.events, ['lock', 'prompt']);
    await _lifecycle(t, AppLifecycleState.inactive);
    v.prompt!.complete(false);
    await t.pump();
    await _lifecycle(t, AppLifecycleState.resumed);
    await _foregroundTime(t);
    expect(v.events, ['lock', 'prompt']);
    expect(v.unlocked, isFalse);
    final master = find.widgetWithText(TextField, '主密码');
    expect(master, findsOneWidget);
    await t.enterText(master, 'synthetic-test-password');
    final submit = find.widgetWithText(FilledButton, '解锁');
    await t.ensureVisible(submit);
    await t.tap(submit);
    await t.pumpAndSettle();
    expect(v.events, ['lock', 'prompt', 'password']);
    expect(find.text('测试平台'), findsOneWidget);
  }, variant: ios);

  testWidgets('手动锁定不会在当前前台会话立即触发生物识别', (t) async {
    final v = _LockVault(biometricEnabled: true);
    await _start(t, v);
    await t.tap(find.byTooltip('锁定保险箱'));
    await _foregroundTime(t);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.resumed);
    await _foregroundTime(t);
    expect(v.events, ['lock']);
    expect(v.unlocked, isFalse);
    expect(find.widgetWithText(TextField, '主密码'), findsOneWidget);
  }, variant: ios);

  testWidgets('Mac 原生窗口失活或最小化立即锁定，Flutter hidden 幂等，恢复验证一次', (t) async {
    final v = _LockVault(biometricEnabled: true);
    await _start(t, v);
    await _lifecycle(t, AppLifecycleState.inactive);
    expect(v.unlocked, isTrue);
    await _macEvent(t, 'background');
    expect(v.events, ['lock']);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.hidden);
    await _macEvent(t, 'background');
    expect(v.events, ['lock']);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _macEvent(t, 'foreground');
    await _lifecycle(t, AppLifecycleState.resumed);
    await _macEvent(t, 'foreground');
    await _foregroundTime(t);
    expect(v.events, ['lock', 'prompt']);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.resumed);
    await _macEvent(t, 'foreground');
    expect(v.events, ['lock', 'prompt']);
    v.prompt!.complete(false);
    await _foregroundTime(t);
    await _macEvent(t, 'foreground');
    await _foregroundTime(t);
    expect(v.unlocked, isFalse);
    expect(v.events, ['lock', 'prompt']);
    expect(find.text('解锁保险箱'), findsOneWidget);
  }, variant: mac);

  testWidgets('Mac 最小化状态冷启动保持锁屏，第一次回到窗口才自动请求验证', (t) async {
    final v = _LockVault(biometricEnabled: true)..unlocked = false;
    await _start(t, v, macInitiallyHidden: true);
    expect(v.events, isEmpty);
    await _lifecycle(t, AppLifecycleState.resumed);
    await _foregroundTime(t);
    expect(v.events, isEmpty);
    await _macEvent(t, 'foreground');
    await _foregroundTime(t);
    expect(v.events, ['prompt']);
    v.prompt!.complete(false);
    await _foregroundTime(t);
    expect(find.text('解锁保险箱'), findsOneWidget);
  }, variant: mac);

  testWidgets('后台锁定会关闭含未提交内容的弹窗，解锁后不会重新展示', (t) async {
    final v = _LockVault(biometricEnabled: true);
    await _start(t, v);
    await t.tap(find.text('备忘录'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('新建文件夹'));
    await t.pumpAndSettle();
    final modal = find.byType(AlertDialog);
    await t.enterText(
      find.descendant(of: modal, matching: find.byType(TextFormField)),
      '未提交的私密名称',
    );
    expect(find.text('未提交的私密名称'), findsOneWidget);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.hidden);
    expect(v.unlocked, isFalse);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.resumed);
    await _foregroundTime(t);
    expect(modal, findsNothing);
    v.prompt!.complete(true);
    await _foregroundTime(t);
    expect(find.byKey(const ValueKey('note-new')), findsOneWidget);
    expect(find.text('未提交的私密名称'), findsNothing);
    expect(v.noteFolders, isEmpty);
  }, variant: ios);

  testWidgets('进入后台立即刷新未到自动保存时限的备忘录，然后锁定', (t) async {
    final v = _LockVault();
    await _start(t, v);
    await _prepareDraft(t, v);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.hidden);
    expect(v.events, ['writing']);
    v.writing!.complete();
    await t.pump();
    await t.pump();
    expect(v.events, ['writing', 'saved', 'lock']);
    expect(v.notes.single.body, '仅用于测试的未保存草稿');
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.resumed);
    await _foregroundTime(t);
    expect(find.text('解锁保险箱'), findsOneWidget);
  }, variant: ios);
  testWidgets('手动锁定写入中曾经离开前台，返回后磁盘失败仍须完成锁定', (t) async {
    final v = _LockVault();
    await _start(t, v);
    await _prepareDraft(t, v);
    await t.tap(find.byTooltip('锁定保险箱'));
    await t.pump();
    expect(v.events, ['writing']);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.hidden);
    await _lifecycle(t, AppLifecycleState.inactive);
    await _lifecycle(t, AppLifecycleState.resumed);
    v.writing!.completeError(const VaultException('仅测试：写入失败。'));
    await _foregroundTime(t);
    expect(v.unlocked, isFalse);
    expect(v.events, ['writing', 'lock']);
    expect(find.text('解锁保险箱'), findsOneWidget);
  }, variant: ios);
}
