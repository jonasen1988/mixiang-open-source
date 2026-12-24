import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/main.dart';
import 'package:keyfolio/ui/home.dart';
import 'package:keyfolio/ui/settings.dart';
import 'package:keyfolio/vault/vault.dart';

const _endpoint = 'https://sync.example.com';
final _token = 'a' * 64;

class _WorkerVault extends VaultController {
  _WorkerVault({this.unlocked = false, this.linked = false});

  bool linked, staged = false;
  int checks = 0, attempts = 0, documents = 0;
  String? problem, password;
  Completer<void>? pendingSync;
  @override
  bool unlocked;
  @override
  late final Directory localDirectory;
  @override
  bool get initialized => true;
  @override
  bool get hasVault => unlocked || linked || staged;
  @override
  bool get pendingImport => staged;
  @override
  bool get pendingWorkerImport => staged;
  @override
  bool get workerEnabled => linked;
  @override
  String? get workerEndpoint => linked && unlocked ? _endpoint : null;
  @override
  DateTime? get workerLastSync => linked ? DateTime(2026, 1, 2) : null;
  @override
  Future<void> initialize() async {}
  @override
  Future<void> syncDocuments() async => documents++;
  @override
  Future<bool> applyPersonalAiConfig() async => false;
  @override
  Future<({String? vault, int head})> checkWorker(WorkerConfig config) async {
    checks++;
    return (vault: 'remote', head: 2);
  }

  @override
  Future<void> bootstrapFromWorker(WorkerConfig config) async {
    expect(config.endpoint, _endpoint);
    expect(config.token, _token);
    staged = true;
    notifyListeners();
  }

  @override
  void cancelPendingImport() {
    staged = false;
    notifyListeners();
  }

  @override
  Future<void> unlock(String password) async {
    expect(staged, isTrue);
    expect(password, 'original-password');
    staged = false;
    linked = true;
    unlocked = true;
    notifyListeners();
  }

  @override
  Future<void> unlockWithWorkerPassword(
    String password,
    WorkerConfig config,
  ) async {
    this.password = password;
    expect(config.token, _token);
    throw const VaultException('密码错误');
  }

  @override
  Future<void> connectWorker(WorkerConfig config) async {
    expect(config.token, _token);
    linked = true;
    notifyListeners();
  }

  @override
  Future<void> disconnectWorker() async {
    linked = false;
    notifyListeners();
  }

  @override
  void cancelWorkerRequest() {
    if (pendingSync?.isCompleted == false) {
      pendingSync!.completeError(
        const VaultException('同步已取消', code: 'worker_cancelled'),
      );
    }
  }

  @override
  void lock() {
    unlocked = false;
    notifyListeners();
  }

  @override
  Future<void> syncWorker({bool poll = false}) async {
    attempts++;
    await pendingSync?.future;
    if (problem != null) throw VaultException('暂时无法同步', code: problem);
    notifyListeners();
  }
}

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await Scrollable.ensureVisible(tester.element(finder), alignment: 0.5);
  await tester.pump();
  await tester.tap(finder);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump();
}

Future<void> _submit(WidgetTester tester, {bool testConnection = false}) async {
  await tester.enterText(_key('worker-endpoint'), _endpoint);
  expect(tester.widget<TextField>(_key('worker-token')).obscureText, isTrue);
  await tester.enterText(_key('worker-token'), _token);
  if (testConnection) {
    await _tap(tester, _key('worker-test'));
    expect(find.textContaining('连接成功'), findsOneWidget);
  }
  await _tap(tester, _key('worker-confirm'));
}

Future<void> _until(WidgetTester tester, bool Function() observed) async {
  final watch = Stopwatch()..start();
  while (!observed() && watch.elapsed < const Duration(seconds: 4)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
  expect(observed(), isTrue);
}

void main() {
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);

  testWidgets('iOS 键盘收起时负的底部边距不影响同步对话框', (tester) async {
    final vault = _WorkerVault(linked: true);
    addTearDown(vault.dispose);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpWidget(KeyfolioApp(vault: vault));
    await tester.pumpAndSettle();
    await _tap(tester, _key('worker-open'));
    expect(_key('worker-token'), findsOneWidget);
    tester.view.viewInsets = FakeViewPadding(
      bottom: -48 * tester.view.devicePixelRatio,
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(_key('worker-token'), findsOneWidget);
    tester.view.viewInsets = FakeViewPadding(
      bottom: 72 * tester.view.devicePixelRatio,
    );
    await tester.pump();
    expect(
      MediaQuery.viewInsetsOf(tester.element(find.byType(Dialog))).bottom,
      72,
    );
    tester.view.resetViewInsets();
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('新设备测试连接并打开 Cloudflare 保险箱，返回后可重新选择', (tester) async {
    final vault = _WorkerVault();
    addTearDown(vault.dispose);
    await tester.pumpWidget(KeyfolioApp(vault: vault));
    await tester.pumpAndSettle();
    await _tap(tester, _key('worker-open'));
    await _submit(tester, testConnection: true);
    expect(vault.checks, 1);
    expect(vault.staged, isTrue);
    expect(find.text('解锁 Cloudflare 保险箱'), findsOneWidget);
    expect(find.text('使用恢复密钥'), findsOneWidget);
    await _tap(tester, find.text('返回'));
    expect(vault.staged, isFalse);
    expect(find.text('创建保险箱'), findsOneWidget);
  }, variant: windows);

  testWidgets('进入后台时清除未完成导入的凭据和恢复页面', (tester) async {
    final vault = _WorkerVault();
    addTearDown(vault.dispose);
    await tester.pumpWidget(KeyfolioApp(vault: vault));
    await tester.pumpAndSettle();
    await _tap(tester, _key('worker-open'));
    await _submit(tester);
    await _tap(tester, find.text('使用恢复密钥'));
    expect(find.text('恢复并解锁'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(vault.staged, isFalse);
    expect(find.text('创建保险箱'), findsOneWidget);
    expect(find.text('恢复并解锁'), findsNothing);
  }, variant: windows);

  testWidgets('从 Worker 打开后正常解锁，进入主页即开始同步', (tester) async {
    final dir = Directory.systemTemp.createTempSync('keyfolio-worker-import-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final vault = _WorkerVault();
    addTearDown(vault.dispose);
    await tester.pumpWidget(KeyfolioApp(vault: vault));
    await tester.pumpAndSettle();
    vault.localDirectory = dir;
    await _tap(tester, _key('worker-open'));
    await _submit(tester);
    expect(vault.attempts, 0);
    await tester.enterText(find.byType(TextField), 'original-password');
    await _tap(tester, find.text('解锁'));
    await _until(tester, () => vault.attempts == 1);
    expect(find.byType(VaultHome), findsOneWidget);
    expect(vault.documents, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: windows);

  testWidgets('已关联设备可以重新输入凭据并使用远端最新主密码', (tester) async {
    final vault = _WorkerVault(linked: true);
    addTearDown(vault.dispose);
    await tester.pumpWidget(KeyfolioApp(vault: vault));
    await tester.pumpAndSettle();
    await _tap(tester, _key('worker-open'));
    await _submit(tester);
    expect(find.text('解锁 Cloudflare 保险箱'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'new-password');
    await _tap(tester, find.text('解锁'));
    expect(vault.password, 'new-password');
    await _tap(tester, find.text('返回本机保险箱'));
    expect(find.text('解锁保险箱'), findsOneWidget);
  }, variant: windows);

  testWidgets('已关联 Worker 优先于 iCloud，前台同步防抖、退避并允许手动重试', (tester) async {
    final dir = Directory.systemTemp.createTempSync('keyfolio-worker-ui-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final prefs = File('${dir.path}/device-settings.json')
      ..writeAsStringSync('{"sync":true}');
    final vault = _WorkerVault(unlocked: true, linked: true)
      ..localDirectory = dir;
    addTearDown(vault.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: VaultHome(vault: vault, onLock: () {}, openedFromICloud: false),
      ),
    );
    await _until(tester, () => vault.attempts == 1);
    await tester.tap(find.text('设置').first);
    await tester.pumpAndSettle();
    expect(vault.documents, 0);
    expect(jsonDecode(prefs.readAsStringSync())['sync'], isFalse);
    expect(
      tester.widget<SwitchListTile>(_key('icloud-sync-toggle')).onChanged,
      isNull,
    );
    final settings = tester.widget<VaultSettings>(find.byType(VaultSettings));
    settings.onRestore();
    settings.onRestore();
    await tester.pump(const Duration(milliseconds: 900));
    expect(vault.attempts, 1);
    vault.problem = 'offline';
    await tester.pump(const Duration(seconds: 1));
    expect(vault.attempts, 2);
    await tester.pump(const Duration(seconds: 9));
    expect(vault.attempts, 2);
    vault.problem = 'worker_auth';
    await tester.pump(const Duration(seconds: 2));
    expect(vault.attempts, 3);
    await tester.pump(const Duration(minutes: 1));
    expect(vault.attempts, 3);
    expect(find.textContaining('令牌无效'), findsOneWidget);
    vault.problem = null;
    await _tap(tester, _key('worker-sync-now'));
    expect(vault.attempts, 4);
    expect(find.textContaining('令牌无效'), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(minutes: 1));
    expect(vault.attempts, 4);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(vault.attempts, 5);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('手动锁定立即取消未完成的同步，不再排队重试', (tester) async {
    final dir = Directory.systemTemp.createTempSync('keyfolio-worker-lock-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final vault = _WorkerVault(unlocked: true, linked: true)
      ..localDirectory = dir
      ..pendingSync = Completer<void>();
    addTearDown(vault.dispose);
    await tester.pumpWidget(KeyfolioApp(vault: vault));
    await _until(tester, () => vault.attempts == 1);
    tester.widget<VaultHome>(find.byType(VaultHome)).onLock();
    expect(vault.pendingSync!.isCompleted, isTrue);
    await tester.pumpAndSettle();
    expect(find.text('解锁保险箱'), findsOneWidget);
    await tester.pump(const Duration(minutes: 1));
    expect(vault.attempts, 1);
  }, variant: windows);

  testWidgets('设置连接和断开 Worker，不在设备偏好中写令牌', (tester) async {
    final dir = Directory.systemTemp.createTempSync('keyfolio-worker-config-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final prefs = File('${dir.path}/device-settings.json');
    final vault = _WorkerVault(unlocked: true)..localDirectory = dir;
    addTearDown(vault.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: VaultHome(vault: vault, onLock: () {}, openedFromICloud: false),
      ),
    );
    await tester.tap(find.text('设置').first);
    await tester.pumpAndSettle();
    await _tap(tester, _key('worker-setup'));
    await tester.enterText(_key('worker-endpoint'), _endpoint);
    await tester.enterText(_key('worker-token'), _token);
    await tester.tap(_key('worker-confirm'));
    await _until(tester, () => vault.linked);
    await tester.pumpAndSettle();
    expect(prefs.readAsStringSync(), isNot(contains(_token)));
    await _tap(tester, _key('worker-disconnect'));
    await tester.tap(find.text('断开'));
    await _until(tester, () => !vault.linked);
    await tester.pumpAndSettle();
    expect(
      tester.widget<SwitchListTile>(_key('icloud-sync-toggle')).onChanged,
      isNotNull,
    );
    expect(jsonDecode(prefs.readAsStringSync())['sync'], isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
