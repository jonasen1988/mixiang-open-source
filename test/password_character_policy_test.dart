import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/ui/password_character_policy.dart';

void main() {
  test(
    'rejects the entire edit for mixed pastes, control characters and Unicode',
    () {
      var rejected = 0;
      final formatter = PrintablePasswordFormatter(
        onRejected: () => rejected++,
      );
      const old = TextEditingValue(
        text: 'safe',
        selection: TextSelection(baseOffset: 0, extentOffset: 4),
      );
      const invalid = [
        'a中b',
        'Ａb',
        '！',
        '🔑',
        'e\u0301',
        'a\tb',
        'a\nb',
        'a\rb',
        'a\x00b',
        '\x7f',
      ];
      for (final text in invalid) {
        expect(
          formatter.formatEditUpdate(old, TextEditingValue(text: text)),
          old,
        );
      }
      expect(rejected, invalid.length);
      final ascii = String.fromCharCodes(
        Iterable<int>.generate(95, (i) => i + 32),
      );
      final printable = TextEditingValue(text: ascii);
      expect(formatter.formatEditUpdate(old, printable), printable);
      expect(
        formatter.formatEditUpdate(old, TextEditingValue.empty),
        TextEditingValue.empty,
      );
      expect(rejected, invalid.length);
    },
  );

  test(
    'rejected Mac IME candidate restores the pre-composition selection and text',
    () {
      var rejected = 0;
      final formatter = PrintablePasswordFormatter(
        onRejected: () => rejected++,
      );
      const before = TextEditingValue(
        text: 'abc',
        selection: TextSelection(baseOffset: 1, extentOffset: 2),
      );
      const typing = TextEditingValue(
        text: 'anic',
        selection: TextSelection.collapsed(offset: 3),
        composing: TextRange(start: 1, end: 3),
      );
      expect(formatter.formatEditUpdate(before, typing), typing);
      const candidate = TextEditingValue(
        text: 'a你c',
        selection: TextSelection.collapsed(offset: 2),
      );
      expect(formatter.formatEditUpdate(typing, candidate), before);
      expect(rejected, 1);
      const next = TextEditingValue(text: 'aXc');
      expect(formatter.formatEditUpdate(before, next), next);
    },
  );

  test('legacy passwords allow selection, full replacement and clearing', () {
    var rejected = 0;
    final formatter = PrintablePasswordFormatter(onRejected: () => rejected++);
    const old = TextEditingValue(text: '原🔒');
    final selected = old.copyWith(
      selection: TextSelection(baseOffset: 0, extentOffset: old.text.length),
    );
    expect(formatter.formatEditUpdate(old, selected), selected);
    expect(
      formatter.formatEditUpdate(selected, const TextEditingValue(text: '原;)')),
      selected,
    );
    expect(
      formatter
          .formatEditUpdate(selected, const TextEditingValue(text: ' ASCII '))
          .text,
      ' ASCII ',
    );
    expect(
      formatter.formatEditUpdate(selected, TextEditingValue.empty),
      TextEditingValue.empty,
    );
    expect(rejected, 1);
  });
}
