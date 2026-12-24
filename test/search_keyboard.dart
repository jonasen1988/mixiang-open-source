import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> dismissSearchKeyboardAndRefocus(
  WidgetTester tester,
  Finder field,
  String query,
) async {
  await tester.enterText(field, query);
  tester.view.viewInsets = const FakeViewPadding(bottom: 300);
  addTearDown(tester.view.resetViewInsets);
  await tester.pump();
  expect(tester.testTextInput.isVisible, isTrue);

  final body = tester.widget<Scaffold>(find.byType(Scaffold)).body!;
  final blank =
      tester.getBottomRight(find.byWidget(body)) - const Offset(20, 20);
  await tester.tapAt(blank, kind: PointerDeviceKind.touch);
  await tester.pumpAndSettle();
  expect(tester.testTextInput.isVisible, isFalse);
  expect(tester.widget<TextField>(field).controller!.text, query);

  await tester.tap(field);
  await tester.pump();
  expect(tester.testTextInput.isVisible, isTrue);
}
