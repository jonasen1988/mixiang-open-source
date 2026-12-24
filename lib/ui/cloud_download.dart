import 'dart:async';
import 'package:flutter/material.dart';
import '../vault/vault.dart';
import 'style.dart';
import 'ios_back_swipe.dart';

class CloudDownload extends StatefulWidget {
  const CloudDownload({
    super.key,
    required this.vault,
    required this.onFinished,
    this.replacing = false,
  });
  final VaultController vault;
  final bool replacing;
  final void Function(bool opened, Object? error) onFinished;

  @override
  State<CloudDownload> createState() => _CloudDownloadState();
}

class _CloudDownloadState extends State<CloudDownload> {
  var status = (total: 0, ready: 0, discovering: true, downloading: 0);
  Timer? poll, retry, timeout, emptyTimeout;
  bool finished = false, polling = false;
  bool get active => mounted && !finished;

  @override
  void initState() {
    super.initState();
    poll = Timer.periodic(const Duration(seconds: 1), (_) => _progress());
    timeout = Timer(
      const Duration(minutes: 2),
      () => _finish(
        false,
        const VaultException(
          'iCloud 尚未完成下载。请检查网络及 iCloud 云盘状态，再点「打开已有的 iCloud 保险箱」继续。已下载的文件可以继续使用。',
        ),
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (active) {
        unawaited(_progress());
        unawaited(_open());
      }
    });
  }

  Future<void> _progress() async {
    if (!active || polling) return;
    polling = true;
    try {
      final next = await widget.vault.documentsDownloadStatus();
      if (!active) return;
      if (next.total > 0) {
        emptyTimeout?.cancel();
        emptyTimeout = null;
      }
      if (next != status) setState(() => status = next);
    } on VaultException catch (error) {
      if (active &&
          const {
            'account_changed',
            'icloud_unavailable',
            'icloud_unconfigured',
          }.contains(error.code)) {
        _finish(false, error);
      }
      // The read operation reports other provider errors. A missed metadata
      // sample alone must not prevent a successful read from opening the vault.
    } finally {
      polling = false;
    }
  }

  Future<void> _open() async {
    try {
      if (widget.replacing) {
        await widget.vault.stageICloudReplacement();
      } else {
        await widget.vault.bootstrapFromDocuments();
      }
      if (active) _finish(true, null);
    } catch (error) {
      if (!active) return;
      final expected =
          error is VaultException &&
          (error.code == 'folder_downloading' ||
              error.code == 'cloud_vault_not_found');
      if (!expected) {
        _finish(false, error);
        return;
      }
      // A new device sometimes sees an empty listing before iCloud publishes
      // its first metadata snapshot. Give it time to discover remote files.
      if (error.code == 'cloud_vault_not_found' &&
          status.total == 0 &&
          !status.discovering) {
        emptyTimeout ??= Timer(
          const Duration(seconds: 20),
          () => _finish(
            false,
            const VaultException(
              '还没收到已有的保险箱。请在原设备打开「iCloud 同步」，等它显示「iCloud 云盘已确认上传」后重试。两台设备须登录同一个 Apple 账户。',
              code: 'cloud_vault_not_found',
            ),
          ),
        );
      }
      retry = Timer(const Duration(seconds: 2), _open);
    }
  }

  void _stopTimers() {
    poll?.cancel();
    retry?.cancel();
    timeout?.cancel();
    emptyTimeout?.cancel();
  }

  void _finish(bool opened, Object? error) {
    if (finished) return;
    finished = true;
    _stopTimers();
    if (!opened) widget.vault.cancelPendingImport();
    widget.onFinished(opened, error);
  }

  @override
  void dispose() {
    _stopTimers();
    if (!finished) widget.vault.cancelPendingImport();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final total = status.total, ready = status.ready;
    final reading = total > 0 && ready == total;
    void back() => _finish(false, null);
    return IosBackSwipe(
      onBack: back,
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 450),
                child: Card(
                  elevation: 0,
                  color: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                    side: const BorderSide(color: line),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Align(
                          alignment: Alignment.centerLeft,
                          child: Icon(
                            Icons.cloud_download_outlined,
                            color: leaf,
                            size: 34,
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          total == 0
                              ? '正在查找云端保险箱'
                              : reading
                              ? '正在读取保险箱'
                              : '正在从 iCloud 下载',
                          style: const TextStyle(
                            fontSize: 23,
                            fontWeight: FontWeight.w700,
                            color: ink,
                          ),
                        ),
                        const SizedBox(height: 20),
                        LinearProgressIndicator(
                          value: total == 0 ? null : ready / total,
                          minHeight: 7,
                          borderRadius: BorderRadius.circular(5),
                          semanticsLabel: '保险箱下载进度',
                        ),
                        const SizedBox(height: 12),
                        Text(
                          total == 0
                              ? '正在等待 iCloud 返回文件列表'
                              : '已就绪 $ready / $total 个同步文件',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          status.downloading > 0
                              ? '${status.downloading} 个文件正在下载。完成后会自动进入解锁页。'
                              : '完成后会自动进入解锁页。你也可以返回，稍后继续。',
                          style: const TextStyle(color: slate, height: 1.5),
                        ),
                        const SizedBox(height: 18),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            onPressed: back,
                            icon: const Icon(Icons.arrow_back, size: 18),
                            label: const Text('返回'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
