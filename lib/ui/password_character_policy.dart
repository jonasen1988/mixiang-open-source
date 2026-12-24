import 'package:flutter/services.dart';

import '../vault/password_policy.dart';

const printablePasswordHint = '密码可使用半角英文字母、数字、符号和空格。';

/// Use one instance per input so a rejected IME candidate can undo its
/// temporary composition without leaving phonetic keystrokes in the password.
class PrintablePasswordFormatter extends TextInputFormatter {
  PrintablePasswordFormatter({required this.onRejected, this.onAccepted});

  final VoidCallback onRejected;
  final VoidCallback? onAccepted;
  TextEditingValue? _beforeComposition;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final wasComposing = !oldValue.composing.isCollapsed;
    final isComposing = !newValue.composing.isCollapsed;
    if (!wasComposing) _beforeComposition = null;
    if (oldValue.text != newValue.text && !isPrintablePassword(newValue.text)) {
      final previous = _beforeComposition ?? oldValue;
      _beforeComposition = null;
      onRejected();
      return previous.copyWith(composing: TextRange.empty);
    }
    if (!wasComposing && isComposing) _beforeComposition = oldValue;
    if (!isComposing) _beforeComposition = null;
    if (oldValue.text != newValue.text) onAccepted?.call();
    return newValue;
  }
}
