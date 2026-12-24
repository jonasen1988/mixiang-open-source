import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/main.dart';
import 'package:keyfolio/vault/vault.dart';

const _openExisting = '打开已有的 iCloud 保险箱';

class _NewDevice extends VaultController {
  _NewDevice({this.local = false});

  final bool local;
  final attempts = <String>[];
  var progress = (total: 0, ready: 0, discovering: false, downloading: 0);
  @override
  Future<({int total, int ready, bool discovering, int downloading})>
  documentsDownloadStatus() async => progress;
  VaultException? documentsError;
  bool _staged = false;

  @override
  bool get initialized => true;

  @override
  Future<void> initialize() async {}

  @override
  bool get hasVault => local || _staged;

  @override
  bool get canUnlockWithDocumentsPassword => local && !_staged;

  @override
  bool get hasStagedReplacement => local && _staged;

  @override
  bool get pendingImport => _staged;

  void _stage() {
    _staged = true;
    notifyListeners();
  }

  @override
  Future<void> bootstrapFromDocuments() async {
    attempts.add('documents');
    if (documentsError case final error?) throw error;
    _stage();
  }

  @override
  Future<void> stageICloudReplacement() async {
    attempts.add('replacement');
    _stage();
  }

  @override
  void cancelPendingImport() {
    _staged = false;
    notifyListeners();
  }
}

Future<void> _welcome(WidgetTester tester, _NewDevice vault) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(vault.dispose);
  await tester.pumpWidget(KeyfolioApp(vault: vault));
  await tester.pumpAndSettle();
  expect(
    find.text(
      vault.local
          ? '解锁保险箱'
          : vault.progress.total > 0
          ? 'iCloud 中已有保险箱'
          : '创建个人保险箱',
    ),
    findsOneWidget,
  );
}

Future<void> _tap(WidgetTester tester, String label) async {
  final control = find.text(label);
  await tester.ensureVisible(control);
  await tester.tap(control);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  for (final foundCloudVault in [false, true]) {
    testWidgets(
      '欢迎页直接显示七牛恢复入口（发现云端保险箱 $foundCloudVault）',
      (tester) async {
        const lifecycle = MethodChannel('vault/lifecycle');
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(lifecycle, (_) async => false);
        addTearDown(() => messenger.setMockMethodCallHandler(lifecycle, null));
        final vault = _NewDevice();
        if (foundCloudVault) {
          vault.progress = (
            total: 1,
            ready: 1,
            discovering: false,
            downloading: 0,
          );
        }
        await _welcome(tester, vault);
        expect(find.text('从历史备份恢复'), findsOneWidget);
        expect(find.text('其他备份来源'), findsNothing);
        expect(find.text('从七牛云备份恢复'), findsOneWidget);
        expect(vault.attempts, isEmpty);
      },
      variant: TargetPlatformVariant({
        TargetPlatform.iOS,
        TargetPlatform.macOS,
      }),
    );
  }

  testWidgets('已签名的新 iPhone 一次点击直接从应用云盘进入主密码解锁', (tester) async {
    final vault = _NewDevice();
    await _welcome(tester, vault);
    await _tap(tester, _openExisting);

    expect(vault.attempts, ['documents']);
    expect(find.byType(Dialog), findsNothing);
    expect(find.text('解锁保险箱'), findsOneWidget);
    expect(find.text('确认主密码'), findsNothing);
  });

  for (final (error, expectedHint) in [
    (
      const VaultException('文件夹中尚无完整秘箱。', code: 'cloud_vault_not_found'),
      'iCloud 云盘已确认上传',
    ),
    (const VaultException('同步文件尚未全部到达，请稍后重试。'), '同步文件尚未全部到达'),
  ]) {
    testWidgets('云盘恢复失败后保留首次设置，可重试：$expectedHint', (tester) async {
      final vault = _NewDevice()..documentsError = error;
      await _welcome(tester, vault);
      await _tap(tester, _openExisting);

      if (error.code == 'cloud_vault_not_found') {
        await tester.pump(const Duration(seconds: 21));
        await tester.pump();
      }
      expect(find.textContaining(expectedHint), findsOneWidget);
      expect(find.text('创建个人保险箱'), findsOneWidget);
      expect(vault.pendingImport, isFalse);
      expect(vault.attempts.toSet(), {'documents'});
      final attemptCount = vault.attempts.length;

      vault.documentsError = null;
      await _tap(tester, _openExisting);
      expect(vault.attempts.length, attemptCount + 1);
      expect(find.textContaining(expectedHint), findsNothing);
      expect(find.text('解锁保险箱'), findsOneWidget);
    });
  }

  testWidgets('下载显示真实文件数并自动转到解锁页', (tester) async {
    final vault = _NewDevice()
      ..progress = (total: 4, ready: 1, discovering: false, downloading: 2)
      ..documentsError = const VaultException(
        '正在下载',
        code: 'folder_downloading',
      );
    await _welcome(tester, vault);
    expect(find.text('创建保险箱'), findsNothing);
    expect(find.text(_openExisting), findsOneWidget);
    await _tap(tester, _openExisting);
    expect(find.text('已就绪 1 / 4 个同步文件'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.25,
    );
    expect(find.text('创建个人保险箱'), findsNothing);
    vault.documentsError = null;
    await tester.pump(const Duration(seconds: 3));
    await tester.pump();
    expect(find.text('解锁保险箱'), findsOneWidget);
  });

  testWidgets('等待期间返回会停止重试', (tester) async {
    final vault = _NewDevice()
      ..documentsError = const VaultException(
        '正在下载',
        code: 'folder_downloading',
      );
    await _welcome(tester, vault);
    await _tap(tester, _openExisting);
    await _tap(tester, '返回');
    final attempts = vault.attempts.length;
    await tester.pump(const Duration(seconds: 5));
    expect(vault.attempts.length, attempts);
    expect(find.text('创建个人保险箱'), findsOneWidget);
  });

  testWidgets('iPhone 在下载页取消手势继续等待，完成右滑才返回', (tester) async {
    final vault = _NewDevice()
      ..documentsError = const VaultException(
        '正在下载',
        code: 'folder_downloading',
      );
    await _welcome(tester, vault);
    await _tap(tester, _openExisting);

    final aborted = await tester.startGesture(const Offset(4, 190));
    await aborted.moveBy(const Offset(205, 0));
    await aborted.cancel();
    await tester.pump();
    expect(find.text('返回'), findsOneWidget);

    await tester.dragFrom(const Offset(4, 190), const Offset(205, 0));
    await tester.pumpAndSettle();
    expect(find.text('创建个人保险箱'), findsOneWidget);
    final attempts = vault.attempts.length;
    await tester.pump(const Duration(seconds: 5));
    expect(vault.attempts.length, attempts);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iCloud 不可用时显示错误，不切换其他服务', (tester) async {
    final vault = _NewDevice()
      ..documentsError = const VaultException(
        '此设备暂时无法访问 iCloud。',
        code: 'icloud_unconfigured',
      );
    await _welcome(tester, vault);
    await _tap(tester, _openExisting);
    expect(vault.attempts, ['documents']);
    expect(find.textContaining('暂时无法访问'), findsOneWidget);
    expect(find.text('从其他同步位置打开'), findsNothing);
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('已有本机库时，云库需先验证主密码，可以返回原库', (tester) async {
    final vault = _NewDevice(local: true);
    await _welcome(tester, vault);
    await _tap(tester, _openExisting);
    expect(vault.attempts, ['replacement']);
    expect(find.text('解锁 iCloud 保险箱'), findsOneWidget);
    expect(find.text('用旧版含中文或其他字符的主密码解锁'), findsNothing);
    await _tap(tester, '返回本机保险箱');
    expect(find.text('解锁保险箱'), findsOneWidget);
    expect(vault.hasVault, isTrue);
  });
}
