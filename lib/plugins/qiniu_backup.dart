import 'dart:async';
import 'package:flutter/material.dart';
import '../ui/backup_picker.dart';
import '../ui/qiniu_config.dart';
import '../ui/style.dart';
import '../ui/l10n.dart';
import '../vault/vault.dart';

class QiniuBackupPage extends StatefulWidget {
  const QiniuBackupPage({
    super.key,
    required this.vault,
    required this.active,
    required this.syncEnabled,
    required this.onSync,
    required this.onRestore,
  });

  final VaultController vault;
  final bool Function() active, syncEnabled;
  final Future<void> Function() onSync;
  final VoidCallback onRestore;

  @override
  State<QiniuBackupPage> createState() => _QiniuBackupPageState();
}

class _QiniuBackupPageState extends State<QiniuBackupPage> {
  final navigator = GlobalKey<NavigatorState>();
  bool busy = false, hasError = false;
  String status = '';

  bool get active => mounted && widget.active();

  void _progress(String value) {
    if (active) setState(() => status = value);
  }

  Future<void> _run(Future<void> Function() action) async {
    if (!active || busy) return;
    setState(() {
      busy = true;
      hasError = false;
      status = '';
    });
    try {
      await action();
    } catch (e) {
      if (active) {
        setState(() {
          hasError = true;
          status = displayError(e);
        });
      }
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  Future<bool> _connection(BuildContext inner, {required bool onlyIfMissing}) =>
      configureQiniuBackup(
        inner,
        widget.vault,
        onlyIfMissing: onlyIfMissing,
        active: () => active,
        refreshIfMissing: widget.syncEnabled()
            ? () async {
                if (!active || !widget.syncEnabled()) return;
                _progress('正在从 iCloud 获取七牛云连接设置…');
                try {
                  await widget.vault.syncDocuments();
                } finally {
                  _progress('');
                }
              }
            : null,
        onSaved: () {
          if (active && widget.syncEnabled()) unawaited(widget.onSync());
        },
      );

  Future<void> _create(BuildContext inner) async {
    if (!await _connection(inner, onlyIfMissing: true) || !active) return;
    _progress(
      tr(
        '正在核对七牛云版本并上传加密备份…',
        'Checking Qiniu versions and uploading the encrypted backup…',
      ),
    );
    try {
      await widget.vault.createQiniuBackup();
    } on QiniuRemovalWarning catch (review) {
      if (!active || !inner.mounted) return;
      _progress('');
      final ok = await showDialog<bool>(
        context: inner,
        useRootNavigator: false,
        builder: (ctx) => AlertDialog(
          title: Text(
            tr('确认移除多项备份内容？', 'Remove multiple items from the backup?'),
          ),
          content: Text(review.message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('取消', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('确认替换', 'Replace backup')),
            ),
          ],
        ),
      );
      if (!active || ok != true) return;
      _progress(tr('正在重新核对并上传…', 'Rechecking and uploading…'));
      await widget.vault.confirmQiniuBackup(review);
    }
    _progress('已创建七牛云加密备份');
  }

  Future<void> _restore(BuildContext inner) async {
    final restored = await restoreSelectedBackup(
      inner,
      widget.vault,
      location: BackupLocation.qiniu,
      active: () => active,
      progress: _progress,
      qiniuConnection: ({required onlyIfMissing}) =>
          _connection(inner, onlyIfMissing: onlyIfMissing),
    );
    if (!restored || !active) return;
    widget.onRestore();
    _progress('已恢复备份中的记录');
  }

  @override
  Widget build(BuildContext context) {
    // Keep credentials and restore dialogs inside the plugin route so that
    // concealing that route removes all of its overlays, even with auto-lock off.
    return NavigatorPopHandler<Object?>(
      onPopWithResult: (value) => navigator.currentState?.pop(value),
      child: Navigator(
        key: navigator,
        pages: [
          MaterialPage<void>(
            child: Builder(
              builder: (inner) => Scaffold(
                appBar: AppBar(
                  leading: BackButton(onPressed: () => Navigator.pop(context)),
                  title: const Text('七牛云备份'),
                ),
                body: SafeArea(
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      ListTile(
                        leading: const Icon(Icons.cloud_upload_outlined),
                        title: const Text('备份到七牛云'),
                        subtitle: const Text('通常保留最新一份，遇到版本冲突时保留各份备份'),
                        onTap: busy ? null : () => _run(() => _create(inner)),
                      ),
                      ListTile(
                        leading: const Icon(Icons.restore_rounded),
                        title: const Text('浏览七牛云备份'),
                        subtitle: const Text('恢复资产、账户、备忘录或整个保险箱'),
                        onTap: busy ? null : () => _run(() => _restore(inner)),
                      ),
                      ListTile(
                        leading: const Icon(Icons.key_outlined),
                        title: const Text('七牛云连接设置'),
                        subtitle: const Text('查看或编辑空间、下载域名和访问密钥'),
                        onTap: busy
                            ? null
                            : () => _run(() async {
                                await _connection(inner, onlyIfMissing: false);
                              }),
                      ),
                      if (busy) const LinearProgressIndicator(),
                      if (status.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.all(12),
                          child: Text(
                            status,
                            style: TextStyle(
                              color: hasError
                                  ? Theme.of(context).colorScheme.error
                                  : leaf,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
        onDidRemovePage: (_) {},
      ),
    );
  }
}
