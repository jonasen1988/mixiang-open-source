import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:keyfolio/plugins/app_privacy_menu.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/main.dart';
import 'package:keyfolio/ui/settings.dart';
import 'package:keyfolio/vault/vault.dart';

class _QiniuVault extends VaultController {
  _QiniuVault({this.unlocked = true});
  @override
  bool unlocked;
  @override
  bool get initialized => true;
  @override
  Future<void> initialize() async {}
  bool staged = false, bad = false;
  @override
  bool get hasVault => unlocked || staged;
  @override
  bool get pendingImport => staged;
  final calls = <String>[];
  QiniuBackupConfig? config;
  Future<void> Function()? fetchConfig;
  @override
  Future<void> syncDocuments() async {
    calls.add('取回配置');
    await fetchConfig?.call();
  }

  @override
  Future<QiniuBackupConfig?> qiniuConfig() async => config;
  @override
  Future<void> configureQiniu({
    required String bucket,
    required String downloadDomain,
    required String accessKey,
    required String secretKey,
  }) async {
    calls.add('配置');
    config = QiniuBackupConfig(
      bucket: bucket,
      downloadDomain: downloadDomain,
      accessKey: accessKey,
      secretKey: secretKey,
    );
    bad = false;
  }

  @override
  Future<void> createQiniuBackup() async {
    calls.add('七牛备份');
  }

  @override
  Future<List<VaultBackup>> listQiniuBackups() async {
    calls.add('七牛列表');
    if (bad) throw const VaultException('空间密钥无效');
    return [VaultBackup('qiniu/id', DateTime(2024, 3, 8, 11, 5))];
  }

  @override
  Future<List<VaultBackup>> listBackups() async =>
      throw StateError('错误路由到 iCloud');
  @override
  Future<VaultBackupContents> previewBackupContents(String id) async {
    calls.add('预览/$id');
    return (
      accounts: <VaultAccount>[],
      platforms: <VaultPlatform>[],
      notes: <VaultNote>[],
      noteFolders: <VaultNoteFolder>[],
    );
  }

  @override
  Future<void> restoreBackup(
    String id, {
    String? accountId,
    String? assetId,
    bool asCopy = false,
    String? noteId,
  }) async {
    calls.add('恢复/$id');
  }

  @override
  Future<void> bootstrapFromBackup(String id) async {
    calls.add('打开/$id');
    staged = true;
    notifyListeners();
  }

  @override
  Future<({int total, int ready, bool discovering, int downloading})>
  documentsDownloadStatus() async =>
      (total: 0, ready: 0, discovering: false, downloading: 0);
}

Future<void> _tap(WidgetTester t, Finder target) async {
  await t.ensureVisible(target);
  await t.tap(target);
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
  await t.pump();
}

Future<ForegroundPluginRoute> _settings(
  WidgetTester t,
  _QiniuVault v, {
  bool cloudEnabled = true,
  bool open = true,
}) async {
  final route = ForegroundPluginRoute();
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: VaultSettings(
            vault: v,
            qiniuRoute: route,
            cloudEnabled: cloudEnabled,
            syncing: false,
            syncMessage: '',
            uploadMessage: '',
            fileDownloadFraction: null,
            lastSync: null,
            onToggleCloud: (_) async {},
            onSync: () async {
              v.calls.add('立即推送');
            },
            onRestore: () {},
          ),
        ),
      ),
    ),
  );
  if (open) {
    await _tap(t, find.text('七牛云备份'));
    expect(find.text('备份到七牛云'), findsOneWidget);
  }
  return route;
}

void main() {
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);
  final apple = TargetPlatformVariant({
    TargetPlatform.iOS,
    TargetPlatform.macOS,
  });
  const initial = QiniuBackupConfig(
    bucket: 'synthetic',
    downloadDomain: 'example.invalid',
    accessKey: 'demo-access',
    secretKey: 'demo-secret',
  );
  testWidgets('已配置时一键上传、可查看并编辑掩码密钥、恢复复用确认', (t) async {
    final v = _QiniuVault()..config = initial;
    await _settings(t, v, cloudEnabled: false);
    await _tap(t, find.text('备份到七牛云'));
    expect(v.calls, ['七牛备份']);
    expect(find.byType(Dialog), findsNothing);
    await _tap(t, find.text('七牛云连接设置'));
    final secret = find.descendant(
      of: find.byKey(const ValueKey('qiniu-SecretKey')),
      matching: find.byType(TextField),
    );
    final access = find.descendant(
      of: find.byKey(const ValueKey('qiniu-AccessKey')),
      matching: find.byType(TextField),
    );
    expect(t.widget<TextField>(access).obscureText, isTrue);
    expect(t.widget<TextField>(secret).obscureText, isTrue);
    await _tap(t, find.byTooltip('显示 SecretKey'));
    expect(t.widget<TextField>(secret).obscureText, isFalse);
    expect(t.widget<TextField>(secret).controller!.text, initial.secretKey);
    await t.enterText(secret, 'synthetic-replacement');
    await _tap(t, find.text('保存配置'));
    expect(v.config!.secretKey, 'synthetic-replacement');
    await _tap(t, find.text('浏览七牛云备份'));
    expect(find.text('选择七牛云备份'), findsOneWidget);
    await _tap(t, find.text('2024年3月8日 11:05'));
    await _tap(t, find.text('恢复整份备份'));
    expect(v.calls.last, '预览/qiniu/id');
    await _tap(t, find.text('确认恢复'));
    expect(v.calls.last, '恢复/qiniu/id');
  }, variant: ios);

  testWidgets('同库设备上传前等待 iCloud 取得配置，之后直接浏览', (t) async {
    final v = _QiniuVault();
    final arrival = Completer<void>();
    v.fetchConfig = () async {
      await arrival.future;
      v.config = initial;
    };
    await _settings(t, v);
    await _tap(t, find.text('备份到七牛云'));
    expect(v.calls, ['取回配置']);
    expect(find.text('正在从 iCloud 获取七牛云连接设置…'), findsOneWidget);
    expect(find.byType(TextFormField), findsNothing);
    arrival.complete();
    await t.pumpAndSettle();
    expect(v.calls, ['取回配置', '七牛备份']);
    await _tap(t, find.text('浏览七牛云备份'));
    expect(find.text('选择七牛云备份'), findsOneWidget);
    expect(v.calls, ['取回配置', '七牛备份', '七牛列表']);
    await _tap(t, find.text('更换七牛云连接'));
    expect(
      t
          .widget<TextFormField>(find.byKey(const ValueKey('qiniu-SecretKey')))
          .controller!
          .text,
      initial.secretKey,
    );
    await _tap(t, find.text('保存配置'));
    expect(v.calls, ['取回配置', '七牛备份', '七牛列表', '配置', '立即推送', '七牛列表']);
  }, variant: ios);

  testWidgets('浏览时 iCloud 暂不可用可重试直至收到配置', (t) async {
    final v = _QiniuVault();
    v.fetchConfig = () async {
      throw const VaultException('合成网络故障');
    };
    await _settings(t, v);
    await _tap(t, find.text('浏览七牛云备份'));
    expect(find.text('尚未收到七牛云连接设置'), findsOneWidget);
    expect(find.textContaining('合成网络故障'), findsOneWidget);
    expect(find.text('手动连接设置'), findsOneWidget);
    expect(find.byType(TextFormField), findsNothing);
    v.fetchConfig = () async {
      v.config = initial;
    };
    await _tap(t, find.text('重新同步'));
    expect(find.text('选择七牛云备份'), findsOneWidget);
    expect(v.calls, ['取回配置', '取回配置', '七牛列表']);
  }, variant: ios);

  testWidgets('编辑入口也会先查同库，手动新配保存后立即同步', (t) async {
    final v = _QiniuVault();
    await _settings(t, v);
    await _tap(t, find.text('七牛云连接设置'));
    expect(v.calls, ['取回配置']);
    expect(find.byType(TextFormField), findsNothing);
    await _tap(t, find.text('手动连接设置'));
    await t.enterText(find.byKey(const ValueKey('qiniu-空间名称')), initial.bucket);
    await t.enterText(
      find.byKey(const ValueKey('qiniu-AccessKey')),
      initial.accessKey,
    );
    final secret = find.byKey(const ValueKey('qiniu-SecretKey'));
    await t.ensureVisible(secret);
    await t.enterText(secret, initial.secretKey);
    await _tap(t, find.text('保存配置'));
    expect(v.calls, ['取回配置', '配置', '立即推送']);
  }, variant: ios);

  testWidgets('设置默认同时提供 iCloud 备份和七牛插件，进入页面不查询云端', (t) async {
    final vault = _QiniuVault();
    await _settings(t, vault, open: false);
    expect(find.text('创建加密备份'), findsOneWidget);
    expect(find.text('浏览并恢复备份'), findsOneWidget);
    expect(find.text('插件'), findsOneWidget);
    expect(find.text('应用隐藏'), findsNothing);
    await _tap(t, find.text('七牛云备份'));
    expect(find.text('备份到七牛云'), findsOneWidget);
    expect(vault.calls, isEmpty);
  }, variant: apple);

  testWidgets('保险箱锁定时设置页不会开放七牛插件', (t) async {
    final vault = _QiniuVault(unlocked: false);
    await _settings(t, vault, open: false);
    expect(find.textContaining('七牛'), findsNothing);
  }, variant: ios);

  testWidgets('首次配置不预填个人空间或域名，保存后浏览失败可修复连接', (t) async {
    final v = _QiniuVault();
    await _settings(t, v, cloudEnabled: false);
    await _tap(t, find.text('七牛云连接设置'));
    final domain = find.descendant(
      of: find.byKey(const ValueKey('qiniu-下载域名（选填）')),
      matching: find.byType(TextField),
    );
    final bucket = find.byKey(const ValueKey('qiniu-空间名称'));
    expect(t.widget<TextFormField>(bucket).controller!.text, isEmpty);
    expect(t.widget<TextField>(domain).controller!.text, isEmpty);
    await t.enterText(bucket, initial.bucket);
    await t.enterText(domain, 'https://download.example.test');
    await t.enterText(
      find.byKey(const ValueKey('qiniu-AccessKey')),
      'test-example-only',
    );
    await t.enterText(
      find.byKey(const ValueKey('qiniu-SecretKey')),
      'synthetic-test',
    );
    await _tap(t, find.text('保存配置'));
    expect(v.config!.downloadDomain, 'https://download.example.test');
    expect(v.config!.bucket, initial.bucket);
    v.bad = true;
    await _tap(t, find.text('浏览七牛云备份'));
    expect(find.text('空间密钥无效'), findsOneWidget);
    await _tap(t, find.text('连接设置'));
    await _tap(t, find.text('保存配置'));
    expect(find.text('选择七牛云备份'), findsOneWidget);
  }, variant: ios);

  testWidgets('插件会话收起时一起销毁含密钥的对话框', (t) async {
    final v = _QiniuVault()..config = initial;
    final route = await _settings(t, v, cloudEnabled: false);
    await _tap(t, find.text('七牛云连接设置'));
    await _tap(t, find.byTooltip('显示 SecretKey'));
    expect(find.text(initial.secretKey), findsOneWidget);
    route.close();
    await t.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(find.text('七牛云备份'), findsOneWidget);
    expect(find.text(initial.secretKey), findsNothing);
    expect(find.text('创建加密备份'), findsOneWidget);
  }, variant: ios);

  testWidgets('取回连接设置期间收起插件会话不会继续上传备份', (t) async {
    final v = _QiniuVault();
    final arrival = Completer<void>();
    v.fetchConfig = () async {
      await arrival.future;
      v.config = initial;
    };
    final route = await _settings(t, v);
    await _tap(t, find.text('备份到七牛云'));
    expect(v.calls, ['取回配置']);
    route.close();
    await t.pumpAndSettle();
    arrival.complete();
    await t.pumpAndSettle();
    expect(v.calls, ['取回配置']);
    expect(find.text('七牛云备份'), findsOneWidget);
  }, variant: ios);

  testWidgets('新设备点击七牛恢复，填写空间和两项密钥后才列出可选备份', (t) async {
    const lifecycle = MethodChannel('vault/lifecycle');
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(lifecycle, (_) async => false);
    addTearDown(() => messenger.setMockMethodCallHandler(lifecycle, null));
    final v = _QiniuVault(unlocked: false);
    await t.pumpWidget(KeyfolioApp(vault: v));
    await t.pumpAndSettle();
    expect(find.text('打开已有的 iCloud 保险箱'), findsOneWidget);
    await _tap(t, find.text('从七牛云备份恢复'));
    final access = find.byKey(const ValueKey('qiniu-AccessKey'));
    final secret = find.byKey(const ValueKey('qiniu-SecretKey'));
    expect(t.widget<TextFormField>(access).controller!.text, isEmpty);
    expect(t.widget<TextFormField>(secret).controller!.text, isEmpty);
    await t.enterText(find.byKey(const ValueKey('qiniu-空间名称')), initial.bucket);
    await t.enterText(access, initial.accessKey);
    await _tap(t, find.text('保存配置'));
    expect(v.calls, isEmpty);
    await t.ensureVisible(secret);
    await t.enterText(secret, initial.secretKey);
    await _tap(t, find.text('保存配置'));
    expect(find.text('选择七牛云备份'), findsOneWidget);
    expect(v.calls, ['配置', '七牛列表']);
    await _tap(t, find.text('2024年3月8日 11:05'));
    expect(v.calls.last, '打开/qiniu/id');
    expect(find.text('解锁保险箱'), findsOneWidget);
  }, variant: apple);
}
