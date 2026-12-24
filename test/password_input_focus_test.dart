import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/ui/password_input_focus.dart';

void main() {
  testWidgets('Mac 密码栏连续切换、显示和粘贴时保持输入源，移走焦点或销毁时恢复', (tester) async {
    const channel = MethodChannel('vault/password-input');
    final calls = <bool>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'setPasswordFocus');
      calls.add(call.arguments as bool);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final first = TextEditingController();
    addTearDown(first.dispose);
    var obscure = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: StatefulBuilder(
            builder: (context, update) => Column(
              children: [
                PasswordInputFocus(
                  child: TextField(
                    controller: first,
                    obscureText: obscure,
                    decoration: InputDecoration(
                      suffixIcon: IconButton(
                        onPressed: () => update(() => obscure = !obscure),
                        icon: const Icon(Icons.visibility),
                      ),
                    ),
                  ),
                ),
                const PasswordInputFocus(child: TextField(obscureText: true)),
                const TextField(),
              ],
            ),
          ),
        ),
      ),
    );
    final fields = find.byType(TextField);
    await tester.tap(fields.at(0));
    await tester.pump();
    expect(calls, [true]);
    const original = 'A引号’!🔑𠀀';
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: original,
        selection: TextSelection.collapsed(offset: original.length),
      ),
    );
    await tester.tap(find.byIcon(Icons.visibility));
    await tester.pump();
    expect(first.text, original);
    expect(calls, [true]);
    await tester.tap(fields.at(1));
    await tester.pump();
    expect(calls, [true]);
    await tester.tap(fields.at(2));
    await tester.pump();
    expect(calls, [true, false]);
    await tester.tap(fields.at(1));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(calls, [true, false, true, false]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}
