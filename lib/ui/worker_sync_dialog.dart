import 'package:flutter/material.dart';

import '../vault/vault.dart';
import 'password_input_focus.dart';
import 'style.dart';

enum WorkerAction { connect, open, unlock }

Future<WorkerConfig?> requestWorkerConnection(
  BuildContext context,
  VaultController vault,
  WorkerAction action,
) => showDialog<WorkerConfig>(
  context: context,
  builder: (_) => _WorkerDialog(vault: vault, action: action),
);

class _WorkerDialog extends StatefulWidget {
  const _WorkerDialog({required this.vault, required this.action});
  final VaultController vault;
  final WorkerAction action;

  @override
  State<_WorkerDialog> createState() => _WorkerDialogState();
}

class _WorkerDialogState extends State<_WorkerDialog>
    with WidgetsBindingObserver {
  late final endpoint = TextEditingController(
    text: widget.vault.workerEndpoint,
  );
  final token = TextEditingController();
  bool testing = false;
  String? error, result;
  int generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      ++generation;
      token.clear();
      setState(() {
        testing = false;
        error = result = null;
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    endpoint.dispose();
    token.dispose();
    super.dispose();
  }

  void _edited(String _) {
    if (error != null || result != null) setState(() => error = result = null);
  }

  Future<void> _submit({bool test = false}) async {
    if (testing) return;
    final current = generation;
    try {
      final config = WorkerConfig(
        endpoint: endpoint.text.trim(),
        token: token.text.trim(),
      );
      if (!test) {
        token.clear();
        Navigator.pop(context, config);
        return;
      }
      setState(() {
        testing = true;
        error = result = null;
      });
      final status = await widget.vault.checkWorker(config);
      if (!mounted || current != generation) return;
      final local = widget.vault.navigationVaultId;
      setState(() {
        if (status.vault == null) {
          result = '连接成功。此服务还没有保险箱。';
        } else if (local != null && status.vault != local) {
          error = '此服务中的保险箱与本机不同。';
        } else {
          result = '连接成功。已找到云端保险箱。';
        }
      });
    } catch (e) {
      if (mounted && current == generation) {
        setState(() {
          result = null;
          error = e is VaultException ? e.toString() : '请检查服务地址、设备令牌和网络。';
        });
      }
    } finally {
      if (mounted && current == generation && testing) {
        setState(() => testing = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('连接 Cloudflare Worker'),
    content: SizedBox(
      width: 400,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(switch (widget.action) {
            WorkerAction.connect => '连接后将同步本机加密数据。仅使用你信任的服务，设备令牌加密保存在本机。',
            WorkerAction.open => '从已部署的服务下载加密保险箱，然后在本机输入原主密码解锁。',
            WorkerAction.unlock => '重新输入已连接的服务地址与设备令牌，读取最新的解锁信息。',
          }),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('worker-endpoint'),
            controller: endpoint,
            enabled: !testing,
            enableSuggestions: false,
            autocorrect: false,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.next,
            onChanged: _edited,
            decoration: const InputDecoration(
              labelText: '服务地址',
              hintText: 'https://sync.example.com',
            ),
          ),
          const SizedBox(height: 12),
          PasswordInputFocus(
            child: TextField(
              key: const ValueKey('worker-token'),
              controller: token,
              enabled: !testing,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              autocorrect: false,
              smartDashesType: SmartDashesType.disabled,
              smartQuotesType: SmartQuotesType.disabled,
              obscureText: true,
              keyboardType: TextInputType.visiblePassword,
              onChanged: _edited,
              decoration: const InputDecoration(
                labelText: '设备令牌',
                helperText: '请使用此设备专属的 64 位十六进制令牌。请勿填写主密码或恢复密钥。',
                helperMaxLines: 4,
              ),
            ),
          ),
          const SizedBox(height: 6),
          TextButton.icon(
            key: const ValueKey('worker-test'),
            onPressed: testing ? null : () => _submit(test: true),
            icon: const Icon(Icons.network_check),
            label: Text(testing ? '正在测试…' : '测试连接'),
          ),
          if (testing) const LinearProgressIndicator(),
          if (result != null || error != null)
            Text(
              error ?? result!,
              style: TextStyle(
                color: error == null
                    ? leaf
                    : Theme.of(context).colorScheme.error,
              ),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        key: const ValueKey('worker-confirm'),
        onPressed: testing ? null : () => _submit(),
        child: Text(switch (widget.action) {
          WorkerAction.connect => '连接并同步',
          WorkerAction.open => '打开保险箱',
          WorkerAction.unlock => '继续',
        }),
      ),
    ],
  );
}
