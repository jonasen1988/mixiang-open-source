import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/main.dart';
import 'package:keyfolio/ui/settings.dart';
import 'package:keyfolio/vault/vault.dart';

class _Vault extends VaultController {
  _Vault({this.unlocked = false});

  @override
  final bool unlocked;
  @override
  bool get initialized => true;
  @override
  bool get hasVault => unlocked || staged;
  bool staged = false;
  int picks = 0, exports = 0;
  String? fileId;

  @override
  bool get pendingImport => staged;
  @override
  Future<bool> exportBackupFile() async {
    exports++;
    return true;
  }

  @override
  Future<String?> pickBackupFile() async {
    picks++;
    return fileId;
  }

  @override
  Future<void> bootstrapFromBackup(String id) async {
    expect(id, fileId);
    staged = true;
    notifyListeners();
  }

  @override
  Future<void> initialize() async {}

  @override
  Future<({int total, int ready, bool discovering, int downloading})>
  documentsDownloadStatus() {
    throw StateError('Windows should open the local vault without iCloud.');
  }
}

void main() {
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);

  testWidgets('Windows 首次启动可以直接创建本机保险箱', (tester) async {
    final vault = _Vault();
    addTearDown(vault.dispose);
    await tester.pumpWidget(KeyfolioApp(vault: vault));
    await tester.pumpAndSettle();
    expect(find.text('创建保险箱'), findsOneWidget);
    expect(find.textContaining('iCloud'), findsNothing);
    expect(find.text('从七牛云备份恢复'), findsNothing);
    final restore = find.text('从加密备份文件恢复');
    await tester.ensureVisible(restore);
    await tester.tap(restore);
    await tester.pumpAndSettle();
    expect(vault.picks, 1);
    expect(find.text('创建保险箱'), findsOneWidget);
    vault.fileId = 'picked/backup';
    await tester.tap(restore);
    await tester.pumpAndSettle();
    expect(vault.staged, isTrue);
    expect(find.text('解锁保险箱'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: windows);

  testWidgets('Windows 设置保留可用的本机操作和网络插件', (tester) async {
    final vault = _Vault(unlocked: true);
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
    expect(find.text('自动锁定'), findsOneWidget);
    expect(find.text('修改主密码'), findsOneWidget);
    expect(find.text('聊天'), findsNothing);
    expect(find.text('AI 助手'), findsOneWidget);
    expect(find.textContaining('iCloud'), findsNothing);
    expect(find.text('七牛云备份'), findsNothing);
    expect(find.text('生物识别解锁'), findsNothing);
    final export = find.text('创建加密备份');
    await tester.ensureVisible(export);
    await tester.tap(export);
    await tester.pumpAndSettle();
    expect(vault.exports, 1);
    final restore = find.text('浏览并恢复备份');
    await tester.ensureVisible(restore);
    await tester.tap(restore);
    await tester.pumpAndSettle();
    expect(vault.picks, 1);
    expect(tester.takeException(), isNull);
  }, variant: windows);
}
