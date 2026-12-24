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

class _SetupVault extends _EmptyVault {
  final submitted = <String?>[];
  @override
  Future<String> setup(String password, {String? recoveryCode}) async {
    submitted.add(recoveryCode);
    return recoveryCode ?? 'generated-demo';
  }
}

Future<_SetupVault> _startSetup(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 640);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final vault = _SetupVault();
  addTearDown(vault.dispose);
  await tester.pumpWidget(KeyfolioApp(vault: vault));
  await tester.pumpAndSettle();
  expect(find.byType(TextField), findsNWidgets(2));
  for (var i = 0; i < 2; i++) {
    await tester.enterText(find.byType(TextField).at(i), 'demo-master');
  }
  return vault;
}

Future<void> _tap(WidgetTester tester, String text) async {
  final button = find.text(text);
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  await tester.tap(button);
  await tester.pumpAndSettle();
}

void main() {
  const legacyLink = '用旧版含中文或其他字符的主密码解锁';
  const demo = 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8';
  testWidgets('默认由系统生成恢复密钥，切回时清除手动输入', (tester) async {
    final vault = await _startSetup(tester);
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '系统生成'))
          .selected,
      isTrue,
    );
    await _tap(tester, '手动输入');
    final fields = find.byType(TextField);
    for (final i in [2, 3]) {
      await tester.enterText(fields.at(i), demo);
    }
    await _tap(tester, '系统生成');
    expect(fields, findsNWidgets(2));
    await _tap(tester, '手动输入');
    for (final i in [2, 3]) {
      expect(tester.widget<TextField>(fields.at(i)).controller!.text, isEmpty);
    }
    await _tap(tester, '系统生成');
    await _tap(tester, '创建保险箱');
    expect(vault.submitted, [null]);
    expect(find.text('保存恢复密钥'), findsOneWidget);
    expect(
      tester.widget<SelectableText>(find.byType(SelectableText)).data,
      'generated-demo',
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('手动输入需确认，主密码可见时仍隐藏密钥，成功后清空输入', (tester) async {
    final vault = await _startSetup(tester);
    await tester.tap(find.byTooltip('显示主密码'));
    await _tap(tester, '手动输入');
    await _tap(tester, '创建保险箱');
    expect(find.text('请输入恢复密钥。'), findsOneWidget);
    final fields = find.byType(TextField);
    final entries = [
      for (final i in [2, 3]) tester.widget<TextField>(fields.at(i)),
    ];
    for (final field in entries) {
      expect(field.obscureText, isTrue);
      expect(field.autocorrect, isFalse);
      expect(field.enableIMEPersonalizedLearning, isFalse);
      expect(field.enableSuggestions, isFalse);
    }
    await tester.enterText(fields.at(2), '  $demo ');
    await tester.enterText(fields.at(3), 'other-key');
    await _tap(tester, '创建保险箱');
    expect(find.text('两次输入的恢复密钥不一致。'), findsOneWidget);
    expect(vault.submitted, isEmpty);
    await tester.enterText(fields.at(3), demo);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(vault.submitted, [demo]);
    for (final field in entries) {
      expect(field.controller!.text, isEmpty);
    }
    expect(
      tester.widget<SelectableText>(find.byType(SelectableText)).data,
      demo,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('后台会清除尚未提交的两次恢复密钥输入', (tester) async {
    final vault = await _startSetup(tester);
    await _tap(tester, '手动输入');
    final fields = find.byType(TextField);
    for (final i in [2, 3]) {
      await tester.enterText(fields.at(i), demo);
    }
    for (final state in const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(fields, findsNWidgets(4));
    for (final field in tester.widgetList<TextField>(fields)) {
      expect(field.controller!.text, isEmpty);
    }
    expect(vault.submitted, isEmpty);
  });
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
    expect(find.text('手动输入'), findsNothing);
    final first = find.byType(TextField).first;
    await tester.enterText(first, '旧版主密码');
    await tester.pump();
    expect(tester.widget<TextField>(first).controller!.text, isEmpty);
    expect(find.text(legacyLink), findsNothing);
    await tester.ensureVisible(find.text('使用恢复密钥'));
    await tester.tap(find.text('使用恢复密钥'));
    await tester.pumpAndSettle();
    expect(find.text('系统生成'), findsNothing);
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
