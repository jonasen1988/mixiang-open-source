import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/plugins/ai_selection.dart';
import 'package:keyfolio/ui/style.dart';

void main() {
  testWidgets('iPhone 把选择手柄往下拖过屏幕底部时，能接着跨屏选字', (tester) async {
    final text = List.generate(100, (i) => 'Line $i 继续阅读').join('\n');
    await tester.binding.setSurfaceSize(const Size(390, 580));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(theme: vaultTheme(), home: AiSelectionReader(text)),
    );
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    final controller = tester.widget<TextField>(field).controller!;
    await tester.longPressAt(tester.getTopLeft(field) + const Offset(40, 30));
    await tester.pumpAndSettle();
    final initial = controller.selection;
    final render = tester
        .state<EditableTextState>(find.byType(EditableText))
        .renderEditable;
    final handle = render.localToGlobal(
      render.getEndpointsForSelection(initial).last.point,
    );
    final drag = await tester.startGesture(handle + const Offset(1, 2));
    for (var i = 0; i < 35; i++) {
      await drag.moveTo(
        Offset(130 + (i % 2) * 5, 110 + (i * 20).clamp(0, 466).toDouble()),
      );
      await tester.pump(const Duration(milliseconds: 42));
    }
    await drag.up();
    await tester.pumpAndSettle();
    expect(controller.selection.start, initial.start);
    expect(controller.selection.end, greaterThan(text.indexOf('Line 24')));
    expect(find.text('复制所选'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('Mac 从长消息末尾反向拖到顶边，持续扩选再松开', (tester) async {
    final text = List.generate(100, (i) => 'Line $i 继续阅读').join('\n');
    await tester.pumpWidget(
      MaterialApp(theme: vaultTheme(), home: AiSelectionReader(text)),
    );
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    final scroll = tester.widget<TextField>(field).scrollController!;
    final controller = tester.widget<TextField>(field).controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final mouse = await tester.startGesture(
      tester.getBottomLeft(field) + const Offset(105, -30),
      kind: PointerDeviceKind.mouse,
    );
    await mouse.moveTo(tester.getCenter(field));
    await tester.pump(const Duration(milliseconds: 40));
    await mouse.moveTo(tester.getTopLeft(field) + const Offset(34, 4));
    await tester.pump(const Duration(milliseconds: 40));
    final first = controller.selection;
    await tester.pump(const Duration(milliseconds: 640));
    final extended = controller.selection;
    expect(extended.baseOffset, first.baseOffset);
    expect(extended.extentOffset, lessThan(first.extentOffset));
    await mouse.up();
    await tester.pumpAndSettle();
    expect(controller.selection, extended);
    final offset = scroll.offset;
    await tester.pump(const Duration(milliseconds: 500));
    expect(scroll.offset, offset);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets(
    '长文本手动选字后滚过一屏仍能复制原选区',
    (tester) async {
      final desktop = defaultTargetPlatform == TargetPlatform.macOS;
      final text = List.generate(120, (i) => 'Line $i   长消息测试 😊').join('\n');
      final writes = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          writes.add((call.arguments as Map)['text'] as String);
        }
        if (call.method == 'Clipboard.hasStrings') return {'value': false};
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.binding.setSurfaceSize(
        desktop ? const Size(820, 520) : const Size(375, 667),
      );
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(theme: vaultTheme(), home: AiSelectionReader(text)),
      );
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      final controller = tester.widget<TextField>(field).controller!;
      final point = tester.getTopLeft(field) + const Offset(35, 32);
      if (desktop) {
        final mouse = await tester.startGesture(
          point,
          kind: PointerDeviceKind.mouse,
        );
        await mouse.moveBy(const Offset(120, 75));
        await mouse.up();
      } else {
        await tester.longPressAt(point);
      }
      await tester.pumpAndSettle();
      final selection = controller.selection;
      expect(selection.isCollapsed, isFalse);
      expect(writes, isEmpty);
      if (desktop) {
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: tester.getCenter(field),
            scrollDelta: const Offset(0, 820),
          ),
        );
      } else {
        for (var i = 0; i < 2; i++) {
          await tester.dragFrom(
            tester.getBottomRight(field) - const Offset(60, 60),
            const Offset(0, -412),
          );
          await tester.pumpAndSettle();
        }
      }
      await tester.pumpAndSettle();
      final scroll = tester.state<ScrollableState>(
        find.descendant(of: field, matching: find.byType(Scrollable)),
      );
      expect(
        scroll.position.pixels,
        greaterThan(scroll.position.viewportDimension),
      );
      expect(controller.selection, selection);
      if (desktop) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pump();
        expect(writes.removeLast(), selection.textInside(text));
      }
      await tester.tap(find.text('复制所选'));
      await tester.pumpAndSettle();
      expect(writes, [selection.textInside(text)]);
      expect(find.text('已复制'), findsOneWidget);
    },
    variant: TargetPlatformVariant({TargetPlatform.iOS, TargetPlatform.macOS}),
  );
}
