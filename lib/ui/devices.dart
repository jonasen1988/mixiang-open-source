import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../vault/vault.dart';
import 'l10n.dart';
import 'style.dart';
import 'verify_master_password.dart';

class DevicesPage extends StatefulWidget {
  const DevicesPage({super.key, required this.vault, this.onClose});
  final VoidCallback? onClose;
  final VaultController vault;
  @override
  State<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends State<DevicesPage> {
  static const channel = MethodChannel('vault/apple');
  late final int session = widget.vault.sessionGeneration;
  VaultDevices? state;
  String? error, code;
  Uint8List? qr;
  bool busy = false;
  Timer? timeout;
  bool get active =>
      mounted &&
      widget.vault.unlocked &&
      widget.vault.sessionGeneration == session;
  @override
  void initState() {
    super.initState();
    _run(_reload);
  }

  @override
  void dispose() {
    timeout?.cancel();
    super.dispose();
  }

  Future<void> _reload() async {
    final next = await widget.vault.deviceList();
    if (!active) return;
    timeout?.cancel();
    setState(() {
      state = next;
      qr = null;
      code = null;
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    if (!active || busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } catch (e) {
      if (active) setState(() => error = displayError(e));
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  Future<void> _request() async {
    final value = await widget.vault.deviceRequest();
    if (!active) return;
    final bytes = await channel.invokeMethod<Uint8List>('deviceQrImage', {
      'text': value,
    });
    if (!active) return;
    timeout?.cancel();
    setState(() {
      code = value;
      qr = bytes;
    });
    timeout = Timer(const Duration(minutes: 5), () {
      if (active) {
        setState(() {
          code = null;
          qr = null;
          error = tr('授权码已过期，请重新生成。', 'Code expired. Generate a new one.');
        });
      }
    });
  }

  Future<void> _confirm({
    DeviceRequest? allow,
    String? remove,
    bool? enable,
  }) async {
    final list = state!;
    final title = allow != null
        ? tr('授权 ${allow.label} 同步？', 'Authorize ${allow.label}?')
        : remove != null
        ? tr('移除 ${list.members[remove]}？', 'Remove ${list.members[remove]}?')
        : enable == true
        ? list.enabled
              ? tr('重置受信设备？', 'Reset trusted devices?')
              : tr('开启设备授权？', 'Require approval?')
        : tr('关闭设备授权？', 'Disable device approval?');
    final detail = allow != null
        ? tr(
            '仅批准你正在操作的设备。请核对另一台设备屏幕上的名称。',
            'Check the name on the other screen. Only approve a device you control.',
          )
        : remove != null
        ? tr(
            '设备收到更新后会停止在此版本同步。不会清除已下载的数据。',
            'The device stops syncing in this version once it receives the update. Existing copies remain.',
          )
        : enable == true
        ? tr(
            '仅保留本机授权，其他设备需要重新授权后才能同步。请先更新其他设备。',
            'Only this device will be approved. Update and authorize other devices to sync.',
          )
        : tr(
            '已解锁这个保险箱的设备可以直接同步。',
            'Devices that can unlock this vault can sync without approval.',
          );
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => VerifyMasterPassword(
        vault: widget.vault,
        session: session,
        inputKey: const ValueKey('device-master'),
        confirmKey: const ValueKey('device-confirm'),
        title: title,
        description: detail,
        confirmLabel: tr('确认', 'Confirm'),
        destructive: remove != null || list.enabled && enable != null,
        verify: (password) => widget.vault.updateDevices(
          list,
          password,
          approve: allow,
          remove: remove,
          enabled: enable,
        ),
      ),
    );
    if (saved == true && active) await _reload();
  }

  Future<void> _approve(bool scan) async {
    final String? value;
    if (scan) {
      value = await channel.invokeMethod<String>('deviceQrScan');
    } else {
      var input = '';
      value = await showDialog<String>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(tr('输入另一台设备的授权码', 'Enter the other device’s code')),
          content: TextField(
            autofocus: true,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            maxLength: 1024,
            maxLines: 3,
            onChanged: (v) => input = v,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(tr('取消', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, input),
              child: Text(tr('核对设备', 'Check device')),
            ),
          ],
        ),
      );
    }
    if (!active || value == null || value.trim().isEmpty) return;
    final request = await widget.vault.inspectRequest(value);
    if (active) await _confirm(allow: request);
  }

  @override
  Widget build(BuildContext context) {
    final list = state;
    return Scaffold(
      appBar: AppBar(
        leading: widget.onClose == null
            ? null
            : BackButton(onPressed: widget.onClose),
        title: Text(tr('设备管理', 'Devices')),
        actions: [
          IconButton(
            onPressed: busy ? null : () => _run(_reload),
            tooltip: tr('刷新', 'Refresh'),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                if (busy) const LinearProgressIndicator(),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                if (list != null) ...[
                  Text(
                    list.localLabel,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  Text(
                    tr(
                      '本机 · 同一 iCloud 账户和保险箱',
                      'This device · Same iCloud account and vault',
                    ),
                    style: const TextStyle(color: slate),
                  ),
                  const SizedBox(height: 16),
                  if (!list.enabled || list.trusted)
                    SwitchListTile(
                      value: list.enabled,
                      title: Text(tr('同步需要设备授权', 'Require approval to sync')),
                      onChanged: busy
                          ? null
                          : (enabled) => _run(() => _confirm(enable: enabled)),
                    ),
                  Text(
                    tr(
                      '只控制新版秘箱的 iCloud 同步。无法远程擦除、阻止旧版或撤销备份。新设备仍需先解锁同一个保险箱。',
                      'Applies to iCloud sync in updated apps only. Cannot wipe devices, block older apps or revoke backups. Unlock the same vault on the new device first.',
                    ),
                  ),
                  if (list.enabled && list.trusted) ...[
                    const Divider(height: 32),
                    Text(
                      tr('受信设备', 'Trusted devices'),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    for (final item in list.members.entries)
                      ListTile(
                        title: Text(item.value),
                        subtitle: item.key == list.localId
                            ? Text(tr('本机', 'This device'))
                            : null,
                        trailing: item.key == list.localId
                            ? const Icon(Icons.verified_outlined, color: leaf)
                            : TextButton(
                                onPressed: busy
                                    ? null
                                    : () => _run(
                                        () => _confirm(remove: item.key),
                                      ),
                                child: Text(tr('移除', 'Remove')),
                              ),
                      ),
                    if (Theme.of(context).platform == TargetPlatform.iOS)
                      FilledButton.icon(
                        onPressed: busy
                            ? null
                            : () => _run(() => _approve(true)),
                        icon: const Icon(Icons.qr_code_scanner),
                        label: Text(tr('扫码授权新设备', 'Scan to approve a device')),
                      ),
                    OutlinedButton(
                      onPressed: busy
                          ? null
                          : () => _run(() => _approve(false)),
                      child: Text(tr('输入授权码', 'Enter a code')),
                    ),
                  ] else if (list.enabled) ...[
                    const Divider(height: 32),
                    Text(
                      tr(
                        '用已获授权的 iPhone 扫描，或在已授权的 Mac 上输入授权码。完成后点击刷新。',
                        'Scan with an approved iPhone or enter the code on an approved Mac. Refresh after approval.',
                      ),
                    ),
                    if (qr != null)
                      Image.memory(
                        qr!,
                        height: 240,
                        filterQuality: FilterQuality.none,
                        semanticLabel: tr(
                          '五分钟授权码',
                          'Five-minute authorization code',
                        ),
                      ),
                    if (code != null)
                      SelectableText(
                        code!,
                        style: const TextStyle(fontSize: 12),
                      ),
                    FilledButton.icon(
                      onPressed: busy ? null : () => _run(_request),
                      icon: const Icon(Icons.qr_code),
                      label: Text(tr('生成授权码（5 分钟有效）', 'Generate code (5 min)')),
                    ),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => _run(() => _confirm(enable: true)),
                      child: Text(
                        tr(
                          '旧设备不可用？用主密码重置授权',
                          'Lost access? Reset approvals with master password',
                        ),
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
