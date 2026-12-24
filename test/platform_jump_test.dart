import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/ui/platform_jump.dart';

PointerDeviceKind get _pointerKind =>
    defaultTargetPlatform == TargetPlatform.macOS
    ? PointerDeviceKind.mouse
    : PointerDeviceKind.touch;

void main() {
  final platforms = TargetPlatformVariant({
    TargetPlatform.iOS,
    TargetPlatform.macOS,
  });

  testWidgets('only matching groups occupy space, including during search', (
    tester,
  ) async {
    final groups = ValueNotifier(<String>{'X', 'B', '#'});
    addTearDown(groups.dispose);
    final selected = <String>[];
    final field = find.byType(TextField);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<Set<String>>(
            valueListenable: groups,
            builder: (_, keys, _) => PlatformJump(
              groups: keys,
              onSelected: selected.add,
              child: const Center(child: TextField()),
            ),
          ),
        ),
      ),
    );
    expect(find.text('ABC'), findsOneWidget);
    expect(find.text('123'), findsNothing);
    expect(find.byType(Divider), findsNothing);
    await tester.tap(find.text('ABC'));
    await tester.pumpAndSettle();
    expect(find.text('A'), findsNothing);
    expect(find.text('C'), findsNothing);
    expect(find.text('#'), findsNothing);
    expect(
      tester.getCenter(find.text('B')).dx,
      lessThan(tester.getCenter(find.text('X')).dx),
    );
    await tester.tap(find.text('B'));
    await tester.pumpAndSettle();
    expect(find.text('X'), findsNothing);
    expect(selected, ['B']);

    groups.value = {'7', '3', '0'};
    await tester.pump();
    expect(find.text('ABC'), findsNothing);
    await tester.tap(find.text('123'));
    await tester.pumpAndSettle();
    expect(find.text('0'), findsOneWidget);
    expect(find.text('1'), findsNothing);
    expect(find.text('7'), findsOneWidget);
    await tester.tap(find.text('3'));
    await tester.pumpAndSettle();
    expect(selected, ['B', '3']);
    expect(find.text('3'), findsNothing);

    await tester.enterText(field, '我的');
    groups.value = {'#'};
    await tester.pump();
    expect(find.text('123'), findsNothing);
    expect(find.text('ABC'), findsNothing);
    expect(tester.getTopLeft(field).dx, 0);
    groups.value = {'B'};
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    expect(selected, ['B', '3']);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );
    expect(find.text('我的'), findsOneWidget);
    await tester.tap(find.text('ABC'));
    await tester.pumpAndSettle();
    groups.value = {};
    await tester.pump();
    expect(find.text('B'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(PlatformJump),
        matching: find.byType(ModalBarrier),
      ),
      findsNothing,
    );
  }, variant: platforms);

  testWidgets(
    'picker switches and dismisses without activating underlying content',
    (tester) async {
      final selected = <String>[];
      var taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: PlatformJump(
            groups: const {'A', 'D', '0', '9'},
            onSelected: selected.add,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => taps++,
            ),
          ),
        ),
      );
      for (final key in ['123', 'ABC']) {
        await tester.tap(find.text(key));
        await tester.pumpAndSettle();
      }
      expect(find.text('9'), findsNothing);
      expect(find.text('D'), findsOneWidget);
      await tester.tapAt(const Offset(750, 15));
      await tester.pumpAndSettle();
      expect(find.text('D'), findsNothing);
      expect(taps, 0);
      await tester.tapAt(const Offset(750, 15));
      expect(taps, 1);
      await tester.tap(find.text('123'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('123'));
      await tester.pumpAndSettle();
      expect(find.text('9'), findsNothing);
      await tester.tap(find.text('ABC'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('A'), findsNothing);
      expect(selected, isEmpty);
      await tester.tap(find.text('ABC'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
      await tester.pumpAndSettle();
      expect(selected, ['D']);
      expect(find.text('D'), findsNothing);
    },
    variant: platforms,
  );

  testWidgets('all groups fit in a narrow, short, large-text viewport', (
    tester,
  ) async {
    final selected = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2.5)),
          child: Center(
            child: SizedBox(
              width: 300,
              height: 170,
              child: PlatformJump(
                groups: '1234567890ABCDEFGHIJKLMNOPQRSTUVWXYZ'
                    .split('')
                    .toSet(),
                onSelected: selected.add,
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ABC'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('A').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Z'));
    await tester.pumpAndSettle();
    expect(selected, ['Z']);
    await tester.tap(find.text('123'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('9'));
    await tester.pumpAndSettle();
    expect(selected, ['Z', '9']);
  }, variant: platforms);

  testWidgets(
    'floating jump leaves the list full width and drags without tapping',
    (tester) async {
      const listKey = ValueKey('platform-list');
      final selected = <String>[];
      var taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: PlatformJump(
            groups: const {'A', 'B'},
            onSelected: selected.add,
            child: GestureDetector(
              key: listKey,
              behavior: HitTestBehavior.opaque,
              onTap: () => taps++,
            ),
          ),
        ),
      );
      final bounds = tester.getRect(find.byType(PlatformJump));
      expect(tester.getRect(find.byKey(listKey)), bounds);
      final abc = find.text('ABC');
      final start = tester.getCenter(abc);
      final dx = start.dx < bounds.center.dx ? 180.0 : -180.0;
      final dy = start.dy < bounds.center.dy ? 120.0 : -120.0;
      await tester.drag(abc, Offset(dx, dy), kind: _pointerKind);
      await tester.pumpAndSettle();
      final moved = tester.getCenter(abc);
      // The pan recognizer can consume the first part of a touch drag.
      expect(moved.dx - start.dx, closeTo(dx, 40));
      expect(moved.dy - start.dy, closeTo(dy, 40));
      expect(find.text('A'), findsNothing);
      expect(selected, isEmpty);
      expect(taps, 0);
      await tester.tap(abc, kind: _pointerKind);
      await tester.pumpAndSettle();
      await tester.tap(find.text('B'), kind: _pointerKind);
      await tester.pumpAndSettle();
      expect(selected, ['B']);
      expect(tester.getCenter(abc), moved);
      expect(tester.getRect(find.byKey(listKey)), bounds);
      expect(taps, 0);
      await tester.tapAt(start, kind: _pointerKind);
      expect(taps, 1);
    },
    variant: platforms,
  );

  testWidgets('right and bottom edges keep the picker usable across resize', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final selected = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: PlatformJump(
          groups: '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ'.split('').toSet(),
          onSelected: selected.add,
          child: const SizedBox.expand(),
        ),
      ),
    );
    final abc = find.text('ABC');
    final digits = find.text('123');
    await tester.drag(abc, const Offset(1000, 1000), kind: _pointerKind);
    await tester.pumpAndSettle();
    expect(tester.getCenter(abc).dx, greaterThan(700));
    expect(tester.getCenter(abc).dy, greaterThan(500));
    expect(find.text('A'), findsNothing);
    await tester.tap(abc, kind: _pointerKind);
    await tester.pumpAndSettle();
    expect(find.text('A').hitTestable(), findsOneWidget);
    await tester.tap(find.text('Z'), kind: _pointerKind);
    await tester.pumpAndSettle();
    expect(selected, ['Z']);

    tester.view.physicalSize = const Size(300, 170);
    await tester.pumpAndSettle();
    expect(abc.hitTestable(), findsOneWidget);
    expect(digits.hitTestable(), findsOneWidget);
    await tester.tap(digits, kind: _pointerKind);
    await tester.pumpAndSettle();
    await tester.tap(find.text('9'), kind: _pointerKind);
    await tester.pumpAndSettle();
    expect(selected, ['Z', '9']);
    expect(find.text('9'), findsNothing);
  }, variant: platforms);
}
