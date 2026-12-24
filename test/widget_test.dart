import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/main.dart';
import 'package:keyfolio/vault/vault.dart';

class _EmptyVault extends VaultController {
  _EmptyVault({this.saved = false});
  final bool saved;
  @override
  bool get hasVault => saved;
  @override
  bool get initialized => true;
  @override
  Future<({int total, int ready, bool discovering, int downloading})>
  documentsDownloadStatus() async =>
      (total: 0, ready: 0, discovering: false, downloading: 0);
  @override
  Future<void> initialize() async {}
}

void main() {
  const legacyLink = '用旧版含中文或其他字符的主密码解锁';
  for (final existing in [false, true]) {
    testWidgets('主密码输入与粘贴整次校验，已有保险箱 $existing', (tester) async {
      final vault = _EmptyVault(saved: existing);
      await tester.pumpWidget(KeyfolioApp(vault: vault));
      await tester.pumpAndSettle();
      expect(find.text(legacyLink), findsNothing);
      final fields = find.byType(TextField);
      for (var i = 0; i < (existing ? 1 : 2); i++) {
        final field = fields.at(i);
        await tester.ensureVisible(field);
        const previous = 'English2026! ';
        await tester.enterText(field, previous);
        await tester.enterText(field, 'English中文2026！');
        await tester.pump();
        expect(tester.widget<TextField>(field).controller!.text, previous);
        expect(find.textContaining('本次输入未采用'), findsOneWidget);
        await tester.enterText(field, 'More@123#');
        await tester.pump();
        expect(tester.widget<TextField>(field).controller!.text, 'More@123#');
        expect(find.textContaining('本次输入未采用'), findsNothing);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      vault.dispose();
    });
  }
  testWidgets('解锁页没有旧版字符入口，恢复密钥可重设标准主密码', (tester) async {
    final vault = _EmptyVault(saved: true);
    await tester.pumpWidget(KeyfolioApp(vault: vault));
    await tester.pumpAndSettle();
    final first = find.byType(TextField).first;
    await tester.enterText(first, '旧版主密码');
    await tester.pump();
    expect(tester.widget<TextField>(first).controller!.text, isEmpty);
    expect(find.text(legacyLink), findsNothing);
    await tester.ensureVisible(find.text('使用恢复密钥'));
    await tester.tap(find.text('使用恢复密钥'));
    await tester.pumpAndSettle();
    final replacement = find.byType(TextField).at(1);
    expect(find.text(legacyLink), findsNothing);
    await tester.enterText(replacement, '新的不合规密码');
    await tester.pump();
    expect(tester.widget<TextField>(replacement).controller!.text, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    vault.dispose();
  });
  testWidgets('iPhone 恢复表单右滑回到主密码解锁页', (tester) async {
    final vault = _EmptyVault(saved: true);
    await tester.pumpWidget(KeyfolioApp(vault: vault));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('使用恢复密钥'));
    await tester.tap(find.text('使用恢复密钥'));
    await tester.pumpAndSettle();
    expect(find.text('返回主密码解锁'), findsOneWidget);
    await tester.dragFrom(const Offset(3, 225), const Offset(220, 2));
    await tester.pumpAndSettle();
    expect(find.text('使用恢复密钥'), findsOneWidget);
    expect(find.text('返回主密码解锁'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    vault.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  for (final width in [375.0, 1050.0]) {
    testWidgets('创建保险箱布局与空密码校验，宽度 $width', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final vault = _EmptyVault();
      await tester.pumpWidget(KeyfolioApp(vault: vault));
      await tester.pumpAndSettle();
      expect(find.text('秘箱'), findsOneWidget);
      expect(find.text('打开已有的 iCloud 保险箱'), findsOneWidget);
      await tester.ensureVisible(find.text('创建保险箱'));
      await tester.tap(find.text('创建保险箱'));
      await tester.pumpAndSettle();
      expect(find.text('请输入主密码。'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      vault.dispose();
    });
  }
}
