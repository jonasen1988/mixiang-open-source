import 'package:flutter/material.dart';

import '../vault/vault.dart';
import 'l10n.dart';
import 'password_input_focus.dart';
import 'style.dart';

class VerifyMasterPassword extends StatefulWidget {
  const VerifyMasterPassword({
    super.key,
    required this.vault,
    required this.session,
    required this.inputKey,
    required this.confirmKey,
    required this.title,
    required this.description,
    required this.confirmLabel,
    required this.verify,
    this.destructive = false,
  });

  final VaultController vault;
  final int session;
  final Key inputKey, confirmKey;
  final String title, description, confirmLabel;
  final bool destructive;
  final Future<void> Function(String password) verify;

  @override
  State<VerifyMasterPassword> createState() => _VerifyMasterPasswordState();
}

class _VerifyMasterPasswordState extends State<VerifyMasterPassword>
    with WidgetsBindingObserver {
  final password = TextEditingController();
  bool busy = false;
  String? error;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      password.clear();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    password.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    final vault = widget.vault;
    if (busy || !vault.unlocked || vault.sessionGeneration != widget.session) {
      return;
    }
    if (password.text.isEmpty) {
      setState(
        () => error = tr('请输入当前主密码。', 'Enter your current master password.'),
      );
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.verify(password.text);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (!mounted) return;
      password.clear();
      setState(() {
        busy = false;
        error = displayError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        scrollable: true,
        title: Text(widget.title),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(widget.description),
              const SizedBox(height: 16),
              PasswordInputFocus(
                child: TextField(
                  key: widget.inputKey,
                  controller: password,
                  autofocus: true,
                  enabled: !busy,
                  obscureText: true,
                  enableSuggestions: false,
                  autocorrect: false,
                  enableIMEPersonalizedLearning: false,
                  keyboardType: TextInputType.visiblePassword,
                  smartQuotesType: SmartQuotesType.disabled,
                  smartDashesType: SmartDashesType.disabled,
                  decoration: InputDecoration(
                    labelText: tr('当前主密码', 'Current master password'),
                    errorText: error,
                    errorMaxLines: 3,
                  ),
                  onSubmitted: widget.destructive ? null : (_) => _confirm(),
                ),
              ),
              if (busy) const LinearProgressIndicator(),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context, false),
            child: Text(tr('取消', 'Cancel')),
          ),
          FilledButton(
            key: widget.confirmKey,
            onPressed: busy ? null : _confirm,
            style: widget.destructive
                ? FilledButton.styleFrom(
                    backgroundColor: Theme.of(context).colorScheme.error,
                  )
                : null,
            child: Text(widget.confirmLabel),
          ),
        ],
      ),
    );
  }
}
