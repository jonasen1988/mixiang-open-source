import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/accounts/account_details.dart';
import 'package:keyfolio/accounts/reminders.dart';
import 'package:keyfolio/vault/vault.dart';

void main() {
  const notes = 'Alpha beta\n  示例备注🎈 ';
  final copies = <String>[];

  Future<void> openDetails(WidgetTester tester, {String? assetId}) async {
    copies.clear();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(accountChannel, (call) async {
      if (call.method == 'copy') copies.add(call.arguments as String);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(accountChannel, null));
    await tester.pumpWidget(
      MaterialApp(
        home: AccountDetails(
          platform: const VaultPlatform(id: 'platform', name: '示例平台'),
          account: const VaultAccount(
            id: 'account',
            platformId: 'platform',
            assets: [
              VaultAsset(id: 'first', name: '甲', notes: notes),
              VaultAsset(id: 'blank', name: '乙'),
              VaultAsset(id: 'last', name: '丙', notes: '其他备注'),
            ],
          ),
          assetId: assetId,
        ),
      ),
    );
  }

  testWidgets('账户详情仅为非空资产备注提供整段复制，保留换行、空白和 Unicode', (tester) async {
    await openDetails(tester);
    final buttons = find.byTooltip('复制资产备注');
    expect(buttons, findsNWidgets(2));
    await tester.ensureVisible(buttons.first);
    await tester.tap(buttons.first);
    await tester.pump();
    expect(copies, [notes]);
    expect(find.text('已复制资产备注'), findsOneWidget);
    await tester.ensureVisible(buttons.last);
    await tester.tap(buttons.last);
    await tester.pump();
    expect(copies, [notes, '其他备注']);
  });

  testWidgets('Mac 上拖选资产备注并用 Command+C 仅复制选区', (tester) async {
    await openDetails(tester);
    await tester.ensureVisible(find.text(notes));
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: find.text(notes), matching: find.byType(RichText)),
    );
    final box = paragraph
        .getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 5),
        )
        .first
        .toRect();
    final gesture = await tester.startGesture(
      paragraph.localToGlobal(box.centerLeft + const Offset(1, 0)),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveTo(paragraph.localToGlobal(box.centerRight));
    await gesture.up();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    expect(copies, ['Alpha']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('iPhone 资产详情支持长按复制选区和一键复制整段', (tester) async {
    await openDetails(tester, assetId: 'first');
    expect(find.byTooltip('复制资产备注'), findsOneWidget);
    await tester.longPressAt(
      tester.getTopLeft(find.text(notes)) + const Offset(10, 10),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy'));
    await tester.pumpAndSettle();
    expect(copies, ['Alpha']);
    await tester.tap(find.byTooltip('复制资产备注'));
    await tester.pump();
    expect(copies, ['Alpha', notes]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
