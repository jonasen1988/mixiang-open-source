import 'package:flutter/material.dart';

import 'password_character_policy.dart';
import 'password_input_focus.dart';
import 'style.dart';

class ChangePasswordDialog extends StatefulWidget {
  const ChangePasswordDialog({
    super.key,
    required this.label,
    required this.onSave,
    this.setupHint,
  });
  final String label;
  final Future<void> Function(String current, String next) onSave;
  final String? setupHint;
  bool get initialSetup => setupHint != null;

  @override
  State<ChangePasswordDialog> createState() => _ChangePasswordDialogState();
}

class _ChangePasswordDialogState extends State<ChangePasswordDialog> {
  final current = TextEditingController();
  final next = TextEditingController();
  final confirmation = TextEditingController();
  final rejected = <TextEditingController>{};
  late final formatters = {
    for (final field in [current, next, confirmation])
      field: PrintablePasswordFormatter(
        onRejected: () => setState(() => rejected.add(field)),
        onAccepted: () {
          if (rejected.contains(field)) setState(() => rejected.remove(field));
        },
      ),
  };
  bool saving = false;
  String? error;

  @override
  void dispose() {
    current.dispose();
    next.dispose();
    confirmation.dispose();
    super.dispose();
  }

  Future<void> save() async {
    if (saving) return;
    final validation = !widget.initialSetup && current.text.isEmpty
        ? '请输入当前${widget.label}。'
        : next.text.isEmpty
        ? '请输入新${widget.label}。'
        : next.text != confirmation.text
        ? '两次输入的新${widget.label}不一致。'
        : null;
    if (validation != null) {
      setState(() => error = validation);
      return;
    }
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await widget.onSave(current.text, next.text);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          saving = false;
          error = displayError(e);
        });
      }
    }
  }

  Widget field(
    String label,
    TextEditingController controller, {
    bool last = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: PasswordInputFocus(
      child: TextField(
        controller: controller,
        keyboardType: TextInputType.visiblePassword,
        autofocus: controller == (widget.initialSetup ? next : current),
        enabled: !saving,
        inputFormatters: [formatters[controller]!],
        obscureText: true,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        smartQuotesType: SmartQuotesType.disabled,
        smartDashesType: SmartDashesType.disabled,
        textInputAction: last ? TextInputAction.done : TextInputAction.next,
        onSubmitted: last ? (_) => save() : null,
        decoration: InputDecoration(
          labelText: label,
          errorText: rejected.contains(controller)
              ? printablePasswordHint
              : null,
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('${widget.initialSetup ? '设置' : '修改'}${widget.label}'),
    content: SizedBox(
      width: 370,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.setupHint case final hint?)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Text(hint),
              )
            else
              field('当前${widget.label}', current),
            field('新${widget.label}', next),
            field('确认新${widget.label}', confirmation, last: true),
            if (error != null)
              Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: saving ? null : () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: saving ? null : save,
        child: Text(saving ? '保存中…' : '保存'),
      ),
    ],
  );
}
