import 'vault_resume_location.dart';
import 'l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../plugins/app_privacy_menu.dart';
import '../plugins/ai_assistant.dart';
import '../plugins/ai_record_page.dart';
import '../vault/vault.dart';
import 'style.dart';
import 'platform_support.dart';
import 'worker_sync_dialog.dart';
import 'backup_picker.dart';
import '../plugins/qiniu_backup.dart';
import 'change_password_dialog.dart';
import 'note_security_settings.dart';
import 'verify_master_password.dart';

class VaultSettings extends StatefulWidget {
  const VaultSettings({
    super.key,
    required this.vault,
    this.autoLockEnabled = true,
    this.onToggleAutoLock,
    this.privacyMenu,
    this.qiniuRoute,
    this.aiRoute,
    this.onAiChanged,
    required this.cloudEnabled,
    required this.syncing,
    required this.syncMessage,
    required this.uploadMessage,
    required this.fileDownloadFraction,
    required this.lastSync,
    required this.onToggleCloud,
    this.useICloudVault,
    this.onConfigureWorker,
    required this.onSync,
    required this.onRestore,
    this.onShowPanel,
  });
  final VaultController vault;
  final AppPrivacyMenu? privacyMenu;
  final ForegroundPluginRoute? qiniuRoute, aiRoute;
  final VoidCallback? onAiChanged;
  final bool autoLockEnabled;
  final Future<void> Function(bool)? onToggleAutoLock;
  final bool cloudEnabled, syncing;
  final String syncMessage, uploadMessage;
  final double? fileDownloadFraction;
  final DateTime? lastSync;
  final Future<void> Function(bool) onToggleCloud;
  final Future<void> Function() onSync;
  final Future<void> Function()? useICloudVault;
  final Future<void> Function(WorkerConfig? config)? onConfigureWorker;
  final VoidCallback onRestore;
  final ValueChanged<SettingsPanel>? onShowPanel;
  @override
  State<VaultSettings> createState() => _VaultSettingsState();
}

class _VaultSettingsState extends State<VaultSettings> {
  static const _autoFillChannel = OptionalMethodChannel('vault/autofill');
  Future<void> _openAutoFill() async {
    if (isAndroidDevice &&
        await _autoFillChannel.invokeMethod<bool>('supported') != true) {
      throw const VaultException('需要 Android 8 或更高版本，并且设备须支持系统自动填充。');
    }
    if (!mounted) return;
    await widget.vault.refreshAutoFill();
    if (!mounted) return;
    final error = widget.vault.autoFillError;
    if (error != null) throw VaultException(error);
    if (await _autoFillChannel.invokeMethod<bool>('openSettings') == true ||
        !mounted) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('开启系统自动填充'),
        content: Text(
          isAndroidDevice
              ? '请到 Android 系统设置中的「密码和自动填充」选择秘箱。使用时请核实请求应用和网站，再授权填写所选账户。'
              : '在 iPhone「设置」的密码自动填充选项中勾选「秘箱」。填写账户的网址后，你就能在对应网站或 App 登录时选择这个账户。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  bool busy = false;
  String feedback = '', backupStatus = '';
  void _progress(String status) {
    if (mounted) setState(() => backupStatus = status);
  }

  bool isError = false;
  Future<void> _run(Future<void> Function() task, [String success = '']) async {
    if (busy) return;
    setState(() {
      busy = true;
      feedback = '';
    });
    try {
      await task();
      if (mounted) {
        setState(() {
          feedback = success;
          isError = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          feedback = displayError(e);
          isError = true;
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          backupStatus = '';
        });
      }
    }
  }

  Future<void> _togglePasswordless(bool enabled) async {
    final vault = widget.vault;
    if (!enabled) {
      await _run(vault.disablePasswordless);
      return;
    }
    final session = vault.sessionGeneration;
    await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => VerifyMasterPassword(
        vault: vault,
        session: session,
        inputKey: const ValueKey('passwordless-master'),
        confirmKey: const ValueKey('confirm-passwordless'),
        title: '开启免密解锁？',
        description:
            '开启后，能使用这台已解锁设备的人都能打开秘箱、查看和复制密码。生物识别和自动锁定将关闭。手动锁定后，仍需输入主密码。',
        confirmLabel: '开启免密解锁',
        verify: vault.enablePasswordless,
      ),
    );
  }

  Future<void> _changeMasterPassword() async {
    final changed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ChangePasswordDialog(
        label: '主密码',
        onSave: widget.vault.changeMasterPassword,
      ),
    );
    if (!mounted || changed != true || !widget.vault.unlocked) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('主密码已修改。')));
    if (widget.vault.workerEnabled ||
        (widget.cloudEnabled && widget.useICloudVault == null)) {
      await _run(widget.onSync);
    }
  }

  Future<void> _configureWorker({bool disconnect = false}) async {
    final vault = widget.vault;
    final session = vault.sessionGeneration;
    bool active() =>
        mounted && vault.unlocked && vault.sessionGeneration == session;
    Future<bool> confirm(String title, String text, String action) async =>
        await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(title),
            content: Text(text),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(action),
              ),
            ],
          ),
        ) ==
        true;

    try {
      if (disconnect) {
        final agreed = await confirm(
          '断开 Cloudflare 同步？',
          '本机和云端已有的数据都会保留。本机会移除连接信息，之后的更改只保存在本机。',
          '断开',
        );
        if (agreed && active()) await widget.onConfigureWorker!(null);
        return;
      }
      final config = await requestWorkerConnection(
        context,
        vault,
        WorkerAction.connect,
      );
      if (config == null || !active()) return;
      try {
        await widget.onConfigureWorker!(config);
      } on VaultException catch (e) {
        if (!active()) return;
        if (e.code != 'foreign_vault' || vault.workerEnabled) rethrow;
        final agreed = await confirm(
          '切换到 Cloudflare 里的保险箱？',
          '云端与本机是两个不同的保险箱。输入云端保险箱的主密码并解锁成功后才会切换。本机原保险箱会以加密备份保留。',
          '继续',
        );
        if (agreed && active()) await vault.stageWorkerReplacement(config);
      }
    } catch (e) {
      if (mounted && active()) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(displayError(e))));
      }
    }
  }

  Widget _workerSettings() {
    final vault = widget.vault;
    final enabled = vault.workerEnabled;
    final endpoint = vault.workerEndpoint;
    final last = vault.workerLastSync;
    final disabled = busy || widget.syncing || widget.cloudEnabled;
    return group('跨平台同步', [
      ListTile(
        key: const ValueKey('worker-setup'),
        leading: const Icon(Icons.cloud_sync_outlined),
        title: Text(enabled ? 'Cloudflare 同步已开启' : '连接 Cloudflare Worker'),
        subtitle: Text(
          widget.cloudEnabled
              ? '请先关闭 iCloud 同步'
              : enabled
              ? (endpoint == null ? '请重新配置连接' : '$endpoint\n点击更新连接信息')
              : '通过自托管服务在 iPhone、Mac、Windows 和 Android 之间同步加密保险箱',
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: disabled ? null : () => _run(_configureWorker),
      ),
      if (enabled) ...[
        const Divider(height: 1),
        ListTile(
          key: const ValueKey('worker-sync-now'),
          leading: const Icon(Icons.sync),
          title: Text(widget.syncing ? '正在同步…' : '立即同步'),
          subtitle: Text(
            [
              if (widget.syncMessage.isNotEmpty) widget.syncMessage,
              last == null
                  ? '等待首次同步'
                  : '上次同步 · ${shortDate(last.toLocal(), includeTime: true)}',
            ].join('\n'),
          ),
          onTap: disabled ? null : () => _run(widget.onSync),
        ),
        const Divider(height: 1),
        ListTile(
          key: const ValueKey('worker-disconnect'),
          leading: const Icon(Icons.link_off_outlined),
          title: const Text('断开 Cloudflare 同步'),
          onTap: disabled
              ? null
              : () => _run(() => _configureWorker(disconnect: true)),
        ),
      ],
      if (widget.syncing && !widget.cloudEnabled)
        const LinearProgressIndicator(semanticsLabel: '同步进度'),
    ]);
  }

  Future<void> _create() async {
    if (usesLocalBackup) {
      if (!await widget.vault.exportBackupFile()) return;
    } else {
      await widget.vault.createBackup();
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(usesLocalBackup ? '已保存加密备份文件' : '已创建 iCloud 加密备份'),
        ),
      );
    }
  }

  Future<void> _browse({bool previous = false}) async {
    final vault = widget.vault;
    final session = vault.sessionGeneration;
    bool active() =>
        mounted && vault.unlocked && vault.sessionGeneration == session;
    final restored = await restoreSelectedBackup(
      context,
      vault,
      location: previous
          ? BackupLocation.restorePoint
          : usesLocalBackup
          ? BackupLocation.file
          : BackupLocation.iCloud,
      active: active,
      progress: _progress,
    );
    if (!restored || !mounted || !active()) return;
    widget.onRestore();
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('已恢复备份中的记录')));
  }

  late final _qiniuRoute = widget.qiniuRoute ?? ForegroundPluginRoute();

  late final _aiRoute = widget.aiRoute ?? ForegroundPluginRoute();

  @override
  void dispose() {
    _aiRoute.close();
    _qiniuRoute.close();
    super.dispose();
  }

  void _openAi() {
    final vault = widget.vault;
    if (!vault.unlocked) return;
    final session = vault.sessionGeneration;
    _aiRoute.open(context, (_, routeActive) {
      bool active() =>
          mounted &&
          routeActive() &&
          identical(widget.vault, vault) &&
          vault.unlocked &&
          vault.sessionGeneration == session;
      return AiAssistantPage(
        vault: vault,
        active: active,
        onChanged: () => widget.onAiChanged?.call(),
        onOpen: (inner, target) {
          if (!active()) return;
          Navigator.of(inner).push<void>(
            MaterialPageRoute(
              builder: (_) => AiRecordPage(
                vault: vault,
                target: target,
                onChanged: () => widget.onAiChanged?.call(),
              ),
            ),
          );
        },
      );
    });
  }

  void _openQiniu() {
    final vault = widget.vault;
    if (!vault.unlocked) return;
    final session = vault.sessionGeneration;
    _qiniuRoute.open(
      context,
      (_, routeActive) => QiniuBackupPage(
        vault: vault,
        active: () =>
            mounted &&
            routeActive() &&
            identical(widget.vault, vault) &&
            vault.unlocked &&
            vault.sessionGeneration == session,
        syncEnabled: () =>
            mounted && widget.cloudEnabled && widget.useICloudVault == null,
        onSync: widget.onSync,
        onRestore: widget.onRestore,
      ),
    );
  }

  Widget group(String title, List<Widget> children) => Padding(
    padding: const EdgeInsets.only(bottom: 22),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8, left: 2),
          child: Text(
            title,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: ink,
            ),
          ),
        ),
        Material(
          color: Colors.white,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: line),
          ),
          child: Column(children: children),
        ),
      ],
    ),
  );
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      group('保险箱安全', [
        if (supportsMobileServices) ...[
          ListTile(
            leading: const Icon(Icons.key_outlined),
            title: const Text('系统自动填充'),
            subtitle: Text(
              isAndroidDevice
                  ? '在 Android 系统中选择秘箱，手动确认后填入登录账户'
                  : '用秘箱填写 Safari 和 App 的登录账户',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: busy ? null : () => _run(_openAutoFill),
          ),
          const Divider(height: 1),
        ],
        ListTile(
          key: const ValueKey('change-master-password'),
          leading: const Icon(Icons.password),
          title: const Text('修改主密码'),
          onTap: busy ? null : _changeMasterPassword,
        ),
        const Divider(height: 1),
        SwitchListTile(
          key: const ValueKey('passwordless-toggle'),
          secondary: const Icon(Icons.lock_open_outlined),
          title: const Text('免密解锁'),
          subtitle: Text(
            widget.vault.passwordlessEnabled
                ? '本机打开秘箱时直接进入，手动锁定后需输入主密码。'
                : '仅在本机生效。开启后关闭生物识别和自动锁定。',
          ),
          value: widget.vault.passwordlessEnabled,
          onChanged: busy ? null : _togglePasswordless,
        ),
        const Divider(height: 1),
        if (!isWindowsDesktop) ...[
          SwitchListTile(
            secondary: const Icon(Icons.fingerprint),
            title: const Text('生物识别解锁'),
            subtitle: Text(
              isAndroidDevice ? '使用设备支持的强生物识别方式解锁' : '在这台设备上使用面容 ID 或触控 ID',
            ),
            value: widget.vault.biometricEnabled,
            onChanged: busy || widget.vault.passwordlessEnabled
                ? null
                : (v) => _run(() => widget.vault.setBiometricEnabled(v)),
          ),
          const Divider(height: 1),
        ],
        SwitchListTile(
          key: const ValueKey('auto-lock-toggle'),
          secondary: const Icon(Icons.timer_outlined),
          title: const Text('自动锁定'),
          subtitle: Text(
            widget.vault.passwordlessEnabled
                ? '关闭免密解锁后恢复原设置。'
                : widget.autoLockEnabled
                ? '切到后台、最小化或闲置 5 分钟后锁定。'
                : '已关闭，可手动锁定保险箱。',
          ),
          value: !widget.vault.passwordlessEnabled && widget.autoLockEnabled,
          onChanged:
              busy ||
                  widget.vault.passwordlessEnabled ||
                  widget.onToggleAutoLock == null
              ? null
              : (enabled) => _run(() => widget.onToggleAutoLock!(enabled)),
        ),
        const Divider(height: 1),
        SwitchListTile(
          key: const ValueKey('mask-passwords-toggle'),
          secondary: const Icon(Icons.password_outlined),
          title: const Text('用星号遮挡账户密码'),
          subtitle: const Text('在账户详情和编辑页用 * 遮挡密码，点眼睛可临时查看。复制时仍使用原密码。'),
          value: widget.vault.maskPasswords,
          onChanged: busy
              ? null
              : (enabled) => _run(() => widget.vault.setMaskPasswords(enabled)),
        ),
      ]),
      if (widget.vault.unlocked)
        group(tr('数据管理', 'Data management'), [
          ListTile(
            leading: const Icon(Icons.health_and_safety_outlined),
            title: Text(tr('安全与恢复', 'Security & recovery')),
            subtitle: Text(
              tr('安全体检、回收站和密码历史', 'Checkup, trash and password history'),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: busy
                ? null
                : () => widget.onShowPanel?.call(SettingsPanel.health),
          ),
          if (!usesLocalBackup) ...[
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.devices_outlined),
              title: Text(tr('设备管理', 'Devices')),
              subtitle: Text(
                tr('管理受信设备和扫码授权', 'Manage trusted devices and approvals'),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: busy
                  ? null
                  : () => widget.onShowPanel?.call(SettingsPanel.devices),
            ),
          ],
        ]),
      if (!usesLocalBackup)
        group('同步', [
          SwitchListTile(
            key: const ValueKey('icloud-sync-toggle'),
            secondary: const Icon(Icons.cloud_outlined),
            title: const Text('iCloud 同步'),
            value: widget.cloudEnabled,
            subtitle: Text(
              widget.vault.workerEnabled
                  ? '请先断开 Cloudflare 同步'
                  : '在 iPhone 和 Mac 之间同步加密保险箱',
            ),
            onChanged: busy || widget.syncing || widget.vault.workerEnabled
                ? null
                : (v) => _run(() => widget.onToggleCloud(v)),
          ),
          if (!widget.cloudEnabled &&
              !widget.vault.workerEnabled &&
              widget.syncMessage.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
              child: Text(
                widget.syncMessage,
                style: const TextStyle(color: slate),
              ),
            ),
          if (widget.cloudEnabled) ...[
            const Divider(height: 1),
            ListTile(
              key: const ValueKey('icloud-sync-now'),
              leading: const Icon(Icons.sync),
              title: Text(widget.syncing ? '正在同步…' : '立即同步'),
              subtitle: Text(
                widget.syncMessage.isNotEmpty
                    ? widget.syncMessage
                    : widget.lastSync == null
                    ? '等待首次同步'
                    : '${widget.uploadMessage.isEmpty ? '上次同步' : widget.uploadMessage} · ${shortDate(widget.lastSync!, includeTime: true)}',
              ),
              onTap: busy || widget.syncing ? null : () => _run(widget.onSync),
            ),
            if (widget.syncing)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: LinearProgressIndicator(
                  value: widget.fileDownloadFraction,
                  semanticsLabel: '同步进度',
                ),
              ),
            if (widget.useICloudVault case final action?)
              ListTile(
                leading: const Icon(Icons.cloud_download_outlined),
                title: const Text('使用 iCloud 里的保险箱'),
                onTap: busy || widget.syncing ? null : () => _run(action),
              ),
          ],
        ]),
      if (widget.onConfigureWorker != null) _workerSettings(),
      group('加密备份', [
        ListTile(
          leading: const Icon(Icons.add_to_drive_outlined),
          title: const Text('创建加密备份'),
          subtitle: Text(
            usesLocalBackup ? '将加密快照另存为 .vbackup 文件' : '将当前保险箱的加密快照保存到 iCloud',
          ),
          onTap: busy ? null : () => _run(_create),
        ),
        const Divider(height: 1),
        ListTile(
          leading: const Icon(Icons.restore_rounded),
          title: const Text('浏览并恢复备份'),
          subtitle: Text(
            usesLocalBackup
                ? '从 .vbackup 文件恢复账户、备忘录或整个保险箱'
                : '从 iCloud 备份恢复账户、备忘录或整个保险箱',
          ),
          onTap: busy ? null : () => _run(_browse),
        ),
        if (widget.vault.hasRestorePoint) ...[
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.settings_backup_restore),
            title: Text(tr('恢复前快照', 'Pre-restore snapshot')),
            subtitle: Text(
              tr(
                '查看上一次恢复前的本机数据',
                'Review local data from before the last restore',
              ),
            ),
            onTap: busy ? null : () => _run(() => _browse(previous: true)),
          ),
        ],
      ]),
      if (widget.vault.unlocked)
        group('备忘录', [
          NoteSecuritySettings(
            vault: widget.vault,
            onChanged: widget.onAiChanged,
          ),
        ]),
      if (widget.vault.unlocked)
        group('插件', [
          if (AppPrivacyMenu.included &&
              widget.privacyMenu?.visible == true) ...[
            ListTile(
              leading: const Icon(Icons.visibility_off_outlined),
              title: const Text('应用隐藏'),
              subtitle: Text(
                isAndroidDevice ? '管理工作资料或已授权范围内的应用' : '选择要在这台 iPhone 上隐藏的应用',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: busy ? null : () => widget.privacyMenu?.open(context),
            ),
            const Divider(height: 1),
          ],
          if (!isWindowsDesktop) ...[
            ListTile(
              leading: const Icon(Icons.cloud_upload_outlined),
              title: const Text('七牛云备份'),
              trailing: const Icon(Icons.chevron_right),
              onTap: busy ? null : _openQiniu,
            ),
            const Divider(height: 1),
          ],
          ListTile(
            leading: const Icon(Icons.chat_bubble_outline),
            title: const Text('AI 助手'),
            trailing: const Icon(Icons.chevron_right),
            onTap: busy ? null : _openAi,
          ),
        ]),
      if (busy && !widget.syncing) const LinearProgressIndicator(),
      if (busy && backupStatus.isNotEmpty) Text(backupStatus),
      if (feedback.isNotEmpty)
        Text(
          feedback,
          style: TextStyle(
            color: isError ? Theme.of(context).colorScheme.error : leaf,
          ),
        ),
    ],
  );
}
