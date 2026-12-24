import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ui/style.dart';

part 'app_privacy_android.dart';

typedef _PrivacyStatus = ({
  bool supported,
  bool enabled,
  bool authorized,
  bool hidden,
  int count,
  bool autoHide,
  bool android,
  bool canProvision,
  String role,
});

class AppPrivacyPage extends StatefulWidget {
  const AppPrivacyPage({super.key, this.onChangePassword});

  final void Function(BuildContext)? onChangePassword;

  @override
  State<AppPrivacyPage> createState() => _AppPrivacyPageState();
}

class _AppPrivacyPageState extends State<AppPrivacyPage>
    with WidgetsBindingObserver {
  static const channel = MethodChannel('vault/app-privacy');
  _PrivacyStatus? state;
  String? pending, error;
  List<_AndroidApp>? picker;
  bool confirmProfile = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_run('status'));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState next) {
    if (next == AppLifecycleState.resumed) unawaited(_run('status'));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // Locking the vault removes this route, including while Screen Time UI is open.
    if (pending == 'pick' || pending == 'enable') {
      unawaited(
        channel.invokeMethod<void>('dismiss').catchError((Object _) {}),
      );
    }
    super.dispose();
  }

  Future<_PrivacyStatus> _request(String method, [Object? arguments]) async {
    final result = await channel.invokeMethod<Object?>(method, arguments);
    return switch (result) {
      {
        'supported': bool supported,
        'enabled': bool enabled,
        'authorized': bool authorized,
        'hidden': bool hidden,
        'count': int count,
      }
          when count >= 0 =>
        (
          supported: supported,
          enabled: enabled,
          authorized: authorized,
          hidden: hidden,
          count: count,
          autoHide: result['autoHide'] != false,
          android: result['android'] == true,
          canProvision: result['canProvision'] == true,
          role: result['role'] as String? ?? '',
        ),
      _ => throw const FormatException('无法读取应用隐藏状态，请重试。'),
    };
  }

  Future<void> _run(String method, [Object? arguments]) async {
    if (pending != null) return;
    setState(() {
      pending = method;
      error = null;
    });
    try {
      if (method == 'androidApps') {
        final apps = await _androidApps(channel);
        if (mounted) setState(() => picker = apps);
        return;
      }
      if (method == 'androidProvision') {
        setState(() => confirmProfile = false);
        await channel.invokeMethod<void>(method);
        return;
      }
      final result = await _request(method, arguments);
      if (mounted) {
        setState(() {
          state = result;
          if (method == 'androidSelect' || !result.authorized) picker = null;
        });
      }
    } catch (e) {
      if (!mounted) return;
      _PrivacyStatus? current;
      // Permissions may have been revoked between showing the page and applying.
      if (method != 'status') {
        try {
          current = await _request('status');
        } on Exception {
          // Keep the error and offer a retry before enabling actions again.
        }
      }
      if (mounted) {
        setState(() {
          state = current;
          picker = null;
          error = e is MissingPluginException
              ? '这个安装包无法使用应用隐藏。'
              : displayError(e);
        });
      }
    } finally {
      if (mounted) setState(() => pending = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final value = state;
    final busy = pending != null;
    if (picker case final apps?) {
      return _PrivacyAppPicker(
        apps: apps,
        busy: busy,
        cancel: () => setState(() => picker = null),
        save: (selection) => _run('androidSelect', selection),
      );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('应用隐藏')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          children: [
            if (value != null && !value.supported)
              const ListTile(title: Text('此插件需要 iOS 16 或更高版本。')),
            if (value != null && value.supported) ...[
              if (value.android)
                _AndroidPolicyControls(
                  state: value,
                  busy: busy,
                  run: _run,
                  confirmProfile: confirmProfile,
                  confirm: (yes) => setState(() => confirmProfile = yes),
                )
              else ...[
                Card(
                  child: SwitchListTile(
                    title: const Text('启用应用隐藏'),
                    subtitle: Text(
                      value.enabled
                          ? '停用后会恢复显示，并清空本插件的选择。'
                          : '首次启用时，需要授权使用这台 iPhone 的屏幕使用时间。',
                    ),
                    value: value.enabled,
                    onChanged: busy
                        ? null
                        : (on) => _run(on ? 'enable' : 'disable'),
                  ),
                ),
                if (value.enabled && !value.authorized)
                  ListTile(
                    title: const Text('需要屏幕使用时间授权'),
                    trailing: TextButton(
                      onPressed: busy ? null : () => _run('enable'),
                      child: const Text('重新授权'),
                    ),
                  ),
                if (value.enabled && value.authorized) ...[
                  const SizedBox(height: 12),
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.apps),
                      title: const Text('选择应用'),
                      subtitle: Text(
                        value.hidden
                            ? '正在隐藏 ${value.count} 个应用。更改选择并保存后生效。'
                            : '已选择 ${value.count} 个应用',
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: busy ? null : () => _run('pick'),
                    ),
                  ),
                ],
                if (value.enabled && (value.authorized || value.hidden)) ...[
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    icon: Icon(
                      value.hidden
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                    label: Text(value.hidden ? '恢复显示' : '隐藏所选应用'),
                    onPressed: busy || (value.count == 0 && !value.hidden)
                        ? null
                        : () => _run(value.hidden ? 'show' : 'hide'),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '隐藏后无法打开所选应用，回到这里点「恢复显示」即可。'
                    '如果误选了秘箱，可在系统「设置 → 屏幕使用时间」中撤销秘箱的授权。',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ],
              const SizedBox(height: 20),
              Card(
                child: Column(
                  children: [
                    ListTile(
                      title: const Text('修改开启密码'),
                      subtitle: const Text('在「我的平台」搜索框输入，显示本机的菜单'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: busy
                          ? null
                          : () => widget.onChangePassword?.call(context),
                    ),
                    const Divider(height: 1),
                    SwitchListTile(
                      title: const Text('进入后台后自动隐藏菜单'),
                      subtitle: Text(
                        value.autoHide
                            ? '返回后需重新输入开启密码。'
                            : '解锁秘箱后，菜单会保留在「设置 → 插件」。',
                      ),
                      value: value.autoHide,
                      onChanged: busy
                          ? null
                          : (on) => _run('setMenuAutoHide', on),
                    ),
                  ],
                ),
              ),
            ],
            if (busy)
              const LinearProgressIndicator(semanticsLabel: '正在读取或更新应用隐藏设置'),
            if (error != null) ...[
              const SizedBox(height: 12),
              Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: busy ? null : () => _run('status'),
                  child: const Text('刷新状态'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
