import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/main.dart';
import 'package:keyfolio/ui/home.dart';
import 'package:keyfolio/vault/vault.dart';

const _master = 'test-only';
const _lifecycle = MethodChannel('vault/lifecycle');

class _GateVault extends VaultController {
  @override
  bool unlocked = false;
  @override
  bool biometricEnabled = false;
  @override
  bool passwordlessEnabled = true;
  @override
  bool maskPasswords = true;
  bool paused = false;
  bool credentialMissing = false;
  final events = <String>[];

  @override
  bool get initialized => true;
  @override
  bool get hasVault => true;
  @override
  Directory get localDirectory => throw UnsupportedError('使用默认自动锁定设置');
  @override
  bool get canUnlockPasswordless => passwordlessEnabled && !paused && !unlocked;
  @override
  Future<void> initialize() async {}

  @override
  Future<void> enablePasswordless(String masterPassword) async {
    if (masterPassword != _master) throw const VaultException('当前主密码不正确。');
    events.add('enable');
    biometricEnabled = false;
    passwordlessEnabled = true;
    notifyListeners();
  }

  @override
  Future<void> disablePasswordless() async {
    events.add('disable');
    passwordlessEnabled = false;
    notifyListeners();
  }

  @override
  Future<void> setMaskPasswords(bool value) async {
    maskPasswords = value;
    notifyListeners();
  }

  @override
  Future<void> unlockPasswordless() async {
    events.add('device');
    if (credentialMissing) {
      passwordlessEnabled = false;
      throw const VaultException('本机免密凭据已失效，请用主密码解锁后重新开启。');
    }
    unlocked = true;
    notifyListeners();
  }

  @override
  Future<void> unlockBiometric() async {
    events.add('biometric');
  }

  @override
  Future<void> pausePasswordless() async {
    events.add('pause');
    paused = true;
  }

  @override
  void lock() {
    events.add('lock');
    unlocked = false;
    notifyListeners();
  }

  @override
  Future<void> unlock(String password) async {
    if (password != _master) throw const VaultException('主密码不正确。');
    events.add('master');
    paused = false;
    unlocked = true;
    notifyListeners();
  }
}

Future<void> _start(
  WidgetTester t,
  _GateVault vault, {
  bool hidden = false,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(390, 844);
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final messenger = t.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    _lifecycle,
    (call) async => switch (call.method) {
      'isBackground' || 'isSceneBackground' => hidden,
      _ => null,
    },
  );
  addTearDown(() => messenger.setMockMethodCallHandler(_lifecycle, null));
  await t.pumpWidget(KeyfolioApp(vault: vault));
  await t.pumpAndSettle();
}

Future<void> _event(WidgetTester t, String name) async {
  await t.binding.defaultBinaryMessenger.handlePlatformMessage(
    _lifecycle.name,
    _lifecycle.codec.encodeMethodCall(MethodCall(name)),
    null,
  );
  await t.pumpAndSettle();
}

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _enterMaster(WidgetTester t) async {
  await t.enterText(find.widgetWithText(TextField, '主密码'), _master);
  await _tap(t, find.widgetWithText(FilledButton, '解锁'));
  expect(find.byType(VaultHome), findsOneWidget);
}

void main() {
  final apple = TargetPlatformVariant({
    TargetPlatform.iOS,
    TargetPlatform.macOS,
  });

  testWidgets('免密冷启动只解锁一次，闲置和切到后台不锁库，后台仍遮住内容', (t) async {
    final vault = _GateVault();
    await _start(t, vault);
    expect(vault.events, ['device']);
    expect(
      t.widget<VaultHome>(find.byType(VaultHome)).autoLockEnabled,
      isFalse,
    );
    await t.pump(const Duration(minutes: 6));
    await _event(t, 'background');
    expect(find.byType(VaultHome), findsNothing);
    expect(vault.unlocked, isTrue);
    await _event(t, 'foreground');
    expect(find.byType(VaultHome), findsOneWidget);
    expect(vault.events, ['device']);
  }, variant: apple);

  testWidgets('在后台冷启动时等待回到前台后再读取本机免密凭据', (t) async {
    final vault = _GateVault();
    await _start(t, vault, hidden: true);
    expect(vault.events, isEmpty);
    expect(vault.unlocked, isFalse);
    await _event(t, 'foreground');
    expect(vault.events, ['device']);
    expect(find.byType(VaultHome), findsOneWidget);
  }, variant: apple);

  testWidgets('手动锁定先暂停免密，切回前台和重新启动都要用主密码解锁', (t) async {
    final vault = _GateVault();
    await _start(t, vault);
    await _tap(t, find.byTooltip('锁定保险箱'));
    expect(vault.events, ['device', 'pause', 'lock']);
    expect(vault.paused, isTrue);
    await _event(t, 'background');
    await _event(t, 'foreground');
    expect(find.text('解锁保险箱'), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpWidget(KeyfolioApp(vault: vault));
    await t.pumpAndSettle();
    expect(vault.events, ['device', 'pause', 'lock']);
    await _enterMaster(t);
    expect(vault.events, ['device', 'pause', 'lock', 'master']);
    expect(vault.paused, isFalse);
  }, variant: apple);

  testWidgets('免密凭据丢失回到主密码，不循环重试，密码解锁后恢复自动锁定', (t) async {
    final vault = _GateVault()..credentialMissing = true;
    await _start(t, vault);
    expect(vault.unlocked, isFalse);
    expect(find.textContaining('本机免密凭据已失效'), findsOneWidget);
    expect(find.byType(VaultHome), findsNothing);
    await _enterMaster(t);
    expect(vault.events, ['device', 'master']);
    expect(t.widget<VaultHome>(find.byType(VaultHome)).autoLockEnabled, isTrue);
  }, variant: apple);

  testWidgets('设置开启免密后生物识别和自动锁定均关闭，密码遮挡可独立切换', (t) async {
    final vault = _GateVault()
      ..unlocked = true
      ..biometricEnabled = true
      ..passwordlessEnabled = false;
    await _start(t, vault);
    await _tap(t, find.widgetWithText(NavigationDestination, '设置'));
    final biometric = find.widgetWithText(SwitchListTile, '生物识别解锁');
    final autoLock = _key('auto-lock-toggle');
    final mask = _key('mask-passwords-toggle');
    final device = _key('passwordless-toggle');
    SwitchListTile toggle(Finder f) => t.widget<SwitchListTile>(f);
    expect(toggle(mask).value, isTrue);
    expect(toggle(biometric).value, isTrue);
    expect(toggle(autoLock).value, isTrue);
    await _tap(t, device);
    final password = _key('passwordless-master');
    expect(t.widget<TextField>(password).obscureText, isTrue);
    await t.enterText(password, 'incorrect');
    await _tap(t, _key('confirm-passwordless'));
    expect(find.text('当前主密码不正确。'), findsOneWidget);
    expect(t.widget<TextField>(password).controller!.text, isEmpty);
    expect(vault.events, isEmpty);
    expect(vault.biometricEnabled, isTrue);
    expect(vault.passwordlessEnabled, isFalse);
    await t.enterText(password, _master);
    await _tap(t, _key('confirm-passwordless'));
    expect(vault.events, ['enable']);
    expect(toggle(device).value, isTrue);
    for (final f in [autoLock, biometric]) {
      expect(toggle(f).value, isFalse);
      expect(toggle(f).onChanged, isNull);
    }
    expect(
      t.widget<VaultHome>(find.byType(VaultHome)).autoLockEnabled,
      isFalse,
    );
    await _tap(t, mask);
    expect(toggle(mask).value, isFalse);
    expect(toggle(device).value, isTrue);
    await t.pump(const Duration(minutes: 6));
    expect(vault.events, ['enable']);
    await _tap(t, device);
    expect(vault.events, ['enable', 'disable']);
    expect(toggle(autoLock).value, isTrue);
    expect(toggle(biometric).value, isFalse);
    expect(toggle(biometric).onChanged, isNotNull);
    expect(toggle(mask).value, isFalse);
    await t.pump(const Duration(minutes: 6));
    await t.pumpAndSettle();
    expect(vault.events, ['enable', 'disable', 'lock']);
    expect(find.text('解锁保险箱'), findsOneWidget);
  }, variant: apple);
}
