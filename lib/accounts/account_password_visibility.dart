import 'package:flutter/material.dart';

/// Revealing an account password is temporary. Never put this state into
/// the saved account, the editor draft or the device's masking preference.
mixin AccountPasswordVisibility<T extends StatefulWidget>
    on State<T>, WidgetsBindingObserver {
  bool _revealed = false;

  bool get passwordRevealed => _revealed;

  Widget get passwordEye => IconButton(
    tooltip: _revealed ? '隐藏密码' : '显示密码',
    icon: Icon(
      _revealed ? Icons.visibility_off_outlined : Icons.visibility_outlined,
      size: 20,
    ),
    onPressed: () => setState(() => _revealed = !_revealed),
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == false) resetPasswordVisibility();
  }

  void resetPasswordVisibility() => _revealed = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_revealed && state != AppLifecycleState.resumed) {
      setState(resetPasswordVisibility);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
