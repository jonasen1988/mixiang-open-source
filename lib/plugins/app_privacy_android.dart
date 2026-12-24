part of 'app_privacy.dart';

typedef _AndroidApp = ({String name, String package, bool selected});

Future<List<_AndroidApp>> _androidApps(MethodChannel channel) async {
  final apps = await channel.invokeListMethod<Object?>('androidApps');
  if (apps == null) throw const FormatException('无法读取可选应用。');
  final result = <_AndroidApp>[];
  for (final app in apps) {
    if (app case {
      'name': String name,
      'package': String package,
      'selected': bool selected,
    }) {
      result.add((
        name: name.replaceAll(
          RegExp(r'[\x00-\x1f\u202a-\u202e\u2066-\u2069]'),
          ' ',
        ),
        package: package,
        selected: selected,
      ));
    } else {
      throw const FormatException('无法读取可选应用。');
    }
  }
  return result..sort((a, b) => a.name.compareTo(b.name));
}

class _AndroidPolicyControls extends StatelessWidget {
  const _AndroidPolicyControls({
    required this.state,
    required this.busy,
    required this.run,
    required this.confirmProfile,
    required this.confirm,
  });

  final _PrivacyStatus state;
  final bool busy;
  final void Function(String) run;
  final bool confirmProfile;
  final ValueChanged<bool> confirm;

  @override
  Widget build(BuildContext context) {
    final access = switch (state.role) {
      'profile' => '秘箱是当前资料的管理员。',
      'device' => '秘箱已获得设备所有者权限。',
      'delegate' => '管理员已向秘箱委派应用访问权限。',
      _ => '当前资料没有授予秘箱应用管理权限。普通安装或普通设备管理员权限无法隐藏应用。',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(access, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        const Text(
          '仅能管理当前资料中的第三方应用。隐藏会暂时停用应用，保留应用数据。'
          '在工作资料中操作不会影响个人空间里的同名应用。',
        ),
        if (!state.authorized) ...[
          const SizedBox(height: 12),
          Text(
            state.hidden
                ? '需要恢复管理授权后才能恢复显示。请联系管理员，切勿清除秘箱数据。'
                : '若已有由秘箱管理的工作资料，请打开带公文包标记的秘箱。'
                      '若由其他应用管理，Android 8 及以上可请管理员向该资料内的秘箱委派软件包访问权限。',
          ),
          if (state.canProvision && !state.hidden) ...[
            const SizedBox(height: 12),
            if (!confirmProfile)
              OutlinedButton(
                onPressed: busy ? null : () => confirm(true),
                child: const Text('了解如何创建工作资料'),
              )
            else ...[
              const Text(
                'Android 将创建独立的工作资料，并将秘箱设为该资料的管理员。'
                '请仅在你有权管理的设备上操作。系统会说明权限并再次征求同意。\n\n'
                '完成后，打开带公文包标记的秘箱，创建或同步保险箱，再输入 /privacy 设置本资料的开启密码。'
                '请在工作资料中单独安装要管理的应用，个人空间中的应用不会移入。'
                '删除工作资料会清除其中的应用及本地数据。',
              ),
              const SizedBox(height: 8),
              FilledButton(
                onPressed: busy ? null : () => run('androidProvision'),
                child: const Text('前往系统创建工作资料'),
              ),
              TextButton(
                onPressed: busy ? null : () => confirm(false),
                child: const Text('取消'),
              ),
            ],
          ] else if (!state.hidden)
            const Text('当前设备或策略不允许由秘箱创建工作资料。'),
          TextButton(
            onPressed: busy ? null : () => run('status'),
            child: const Text('重新检查授权'),
          ),
        ],
        if (state.authorized || state.enabled)
          Card(
            child: SwitchListTile(
              value: state.enabled,
              title: const Text('启用应用隐藏'),
              subtitle: const Text('停用时先恢复显示，再清空选择。'),
              onChanged: busy || (!state.authorized && state.hidden)
                  ? null
                  : (on) => run(on ? 'enable' : 'disable'),
            ),
          ),
        if (state.enabled && state.authorized) ...[
          Card(
            child: ListTile(
              enabled: !busy && !state.hidden,
              title: const Text('选择应用'),
              subtitle: Text(
                state.hidden
                    ? '有 ${state.count} 个应用待恢复。恢复后可修改选择。'
                    : '已选择 ${state.count} 个应用',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => run('androidApps'),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            icon: Icon(
              state.hidden
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined,
            ),
            label: Text(state.hidden ? '恢复显示' : '隐藏所选应用'),
            onPressed: busy || state.count == 0
                ? null
                : () => run(state.hidden ? 'show' : 'hide'),
          ),
          const SizedBox(height: 8),
          const Text(
            '回到此页点「恢复显示」即可撤销。请先恢复显示，再撤销管理授权、清除秘箱数据或卸载秘箱。'
            '应用选择和开启密码仅保存在本资料中，请妥善保管开启密码。',
          ),
        ],
      ],
    );
  }
}

// Keep the picker inside the protected page. Closing the private route on a
// lock also disposes of the installed application list and unsaved selection.
class _PrivacyAppPicker extends StatefulWidget {
  const _PrivacyAppPicker({
    required this.apps,
    required this.busy,
    required this.cancel,
    required this.save,
  });

  final List<_AndroidApp> apps;
  final bool busy;
  final VoidCallback cancel;
  final ValueChanged<List<String>> save;

  @override
  State<_PrivacyAppPicker> createState() => _PrivacyAppPickerState();
}

class _PrivacyAppPickerState extends State<_PrivacyAppPicker> {
  late final selected = {
    for (final app in widget.apps)
      if (app.selected) app.package,
  };

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: BackButton(onPressed: widget.busy ? null : widget.cancel),
      title: const Text('选择应用'),
      actions: [
        TextButton(
          onPressed: widget.busy ? null : () => widget.save(selected.toList()),
          child: const Text('保存'),
        ),
      ],
    ),
    body: SafeArea(
      child: widget.apps.isEmpty
          ? const Center(child: Text('当前资料中没有可选择的第三方应用。'))
          : ListView.builder(
              itemCount: widget.apps.length,
              itemBuilder: (context, index) {
                final app = widget.apps[index];
                return CheckboxListTile(
                  key: ValueKey(app.package),
                  title: Text(
                    app.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(app.package),
                  value: selected.contains(app.package),
                  onChanged: widget.busy
                      ? null
                      : (on) => setState(() {
                          if (on == true) {
                            selected.add(app.package);
                          } else {
                            selected.remove(app.package);
                          }
                        }),
                );
              },
            ),
    ),
  );
}
