import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Requests direct keyboard input on Mac while a secret field has focus.
/// The platform receives only focus state, never the field's contents.
class PasswordInputFocus extends StatefulWidget {
  const PasswordInputFocus({super.key, required this.child});
  final Widget child;

  @override
  State<PasswordInputFocus> createState() => _PasswordInputFocusState();
}

class _PasswordInputFocusState extends State<PasswordInputFocus> {
  static const _channel = OptionalMethodChannel('vault/password-input');
  static final _focused = <_PasswordInputFocusState>{};
  static bool _scheduled = false;
  static bool _reported = false;

  void _changed(bool active) {
    final changed = active ? _focused.add(this) : _focused.remove(this);
    if (!changed || _scheduled) return;
    _scheduled = true;
    // Focus listeners for the old and new field can run in either order.
    scheduleMicrotask(() {
      _scheduled = false;
      final active = _focused.isNotEmpty;
      if (active == _reported) return;
      _reported = active;
      unawaited(_channel.invokeMethod<void>('setPasswordFocus', active));
    });
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) {
      return widget.child;
    }
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      includeSemantics: false,
      onFocusChange: _changed,
      child: widget.child,
    );
  }

  @override
  void dispose() {
    _changed(false);
    super.dispose();
  }
}
