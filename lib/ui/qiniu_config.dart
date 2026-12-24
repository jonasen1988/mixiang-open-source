import 'package:flutter/material.dart';
import '../vault/vault.dart';

enum _MissingConnection { retry, manual }

Future<bool> configureQiniuBackup(
  BuildContext context,
  VaultController vault, {
  bool onlyIfMissing = false,
  bool Function()? active,
  Future<void> Function()? refreshIfMissing,
  VoidCallback? onSaved,
}) async {
  var existing = await vault.qiniuConfig();
  while (existing == null && refreshIfMissing != null) {
    if (!context.mounted || active?.call() == false) return false;
    String? error;
    try {
      await refreshIfMissing();
    } catch (e) {
      error = e is VaultException ? e.toString() : '暂时无法连接 iCloud。';
    }
    if (!context.mounted || active?.call() == false) return false;
    existing = await vault.qiniuConfig();
    if (existing != null) break;
    if (!context.mounted || active?.call() == false) return false;
    final choice = await showDialog<_MissingConnection>(
      context: context,
      useRootNavigator: false,
      builder: (ctx) => AlertDialog(
        title: const Text('尚未收到七牛云连接设置'),
        content: Text(
          [
            ?error,
            '如果已在另一台设备配置，请确认那台设备已完成 iCloud 同步，然后重试。首次使用可以手动设置。',
          ].join('\n\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('返回'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, _MissingConnection.manual),
            child: const Text('手动连接设置'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, _MissingConnection.retry),
            child: const Text('重新同步'),
          ),
        ],
      ),
    );
    if (choice == null || !context.mounted || active?.call() == false) {
      return false;
    }
    existing = await vault.qiniuConfig();
    if (choice == _MissingConnection.manual) break;
  }
  if (!context.mounted || active?.call() == false) return false;
  if (onlyIfMissing && existing != null) return true;
  final saved =
      await showDialog<bool>(
        context: context,
        useRootNavigator: false,
        builder: (_) =>
            _QiniuForm(vault: vault, existing: existing, active: active),
      ) ??
      false;
  if (!context.mounted || active?.call() == false) return false;
  if (saved) onSaved?.call();
  return saved;
}

class _QiniuForm extends StatefulWidget {
  const _QiniuForm({
    required this.vault,
    required this.existing,
    required this.active,
  });
  final VaultController vault;
  final QiniuBackupConfig? existing;
  final bool Function()? active;
  @override
  State<_QiniuForm> createState() => _QiniuFormState();
}

class _QiniuFormState extends State<_QiniuForm> {
  final form = GlobalKey<FormState>();
  late final bucket = TextEditingController(text: widget.existing?.bucket);
  late final domain = TextEditingController(
    text: widget.existing?.downloadDomain,
  );
  late final access = TextEditingController(
    text: widget.vault.unlocked ? widget.existing?.accessKey : null,
  );
  late final secret = TextEditingController(
    text: widget.vault.unlocked ? widget.existing?.secretKey : null,
  );
  bool showAccess = false, showSecret = false, busy = false;
  String? error;
  @override
  void dispose() {
    for (final c in [bucket, domain, access, secret]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (busy ||
        widget.active?.call() == false ||
        !form.currentState!.validate()) {
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.vault.configureQiniu(
        bucket: bucket.text.trim(),
        downloadDomain: domain.text.trim(),
        accessKey: access.text.trim(),
        secretKey: secret.text.trim(),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          error = e is VaultException ? e.toString() : '无法保存七牛配置，请重试。';
        });
      }
    }
  }

  Widget _field(
    String label,
    TextEditingController c, {
    String? hint,
    bool optional = false,
    bool hidden = false,
    VoidCallback? toggle,
    String? action,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextFormField(
      key: ValueKey('qiniu-$label'),
      controller: c,
      enabled: !busy,
      obscureText: hidden,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      enableInteractiveSelection: true,
      keyboardType: toggle != null
          ? TextInputType.visiblePassword
          : TextInputType.text,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        suffixIcon: toggle == null
            ? null
            : IconButton(
                tooltip: action,
                onPressed: toggle,
                icon: Icon(
                  hidden
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
              ),
      ),
      validator: (s) =>
          !optional && (s ?? '').trim().isEmpty ? '请填写$label' : null,
    ),
  );
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('七牛云连接设置'),
    content: SizedBox(
      width: 420,
      child: SingleChildScrollView(
        child: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.vault.unlocked
                    ? '密钥随保险箱加密保存。'
                    : '输入创建备份时使用的空间和密钥。解锁备份后，配置会随保险箱加密保存。',
              ),
              const SizedBox(height: 16),
              _field('空间名称', bucket),
              _field(
                '下载域名（选填）',
                domain,
                hint: 'https://backup.example.com',
                optional: true,
              ),
              _field(
                'AccessKey',
                access,
                hidden: !showAccess,
                action: showAccess ? '隐藏 AccessKey' : '显示 AccessKey',
                toggle: () => setState(() => showAccess = !showAccess),
              ),
              _field(
                'SecretKey',
                secret,
                hidden: !showSecret,
                action: showSecret ? '隐藏 SecretKey' : '显示 SecretKey',
                toggle: () => setState(() => showSecret = !showSecret),
              ),
              if (error != null)
                Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              if (busy) const LinearProgressIndicator(),
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: busy ? null : () => Navigator.pop(context, false),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: busy ? null : _save, child: const Text('保存配置')),
    ],
  );
}
