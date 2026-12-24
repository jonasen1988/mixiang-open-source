import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../ui/change_password_dialog.dart';
import '../vault/password_policy.dart';
import 'app_privacy.dart';

/// Tracks the route containing a plugin and its private dialogs.
class ForegroundPluginRoute {
  Route<void>? _route;

  void open(
    BuildContext context,
    Widget Function(BuildContext, bool Function() active) builder,
  ) {
    if (_route != null) return;
    late final MaterialPageRoute<void> route;
    bool active() => identical(_route, route) && route.isActive;
    route = MaterialPageRoute<void>(builder: (ctx) => builder(ctx, active));
    _route = route;
    unawaited(
      Navigator.of(context).push(route).whenComplete(() {
        if (identical(_route, route)) _route = null;
      }),
    );
  }

  void close() {
    final route = _route;
    _route = null;
    removeRoute(route);
  }

  static void removeRoute(Route<dynamic>? route) {
    if (route == null || !route.isActive) return;
    void remove() {
      if (route.isActive) route.navigator?.removeRoute(route);
    }

    // A native Mac window transition can arrive while Flutter is rebuilding.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => remove());
    } else {
      remove();
    }
  }
}

class AppPrivacyMenu extends ChangeNotifier {
  // Keep this in sync with the Swift compilation condition for distribution.
  static const included = !bool.fromEnvironment(
    'MIXIANG_WITHOUT_FAMILY_CONTROLS',
  );
  static const _channel = OptionalMethodChannel('vault/app-privacy');
  static const _setupCommand = '/privacy';
  final _page = ForegroundPluginRoute();
  DialogRoute<bool>? _dialog;
  Future<void>? _loading;
  int? _customLength;
  int _session = 0;
  int _generation = 0;
  bool _checking = false;
  bool _needsSetup = false;
  bool _visible = false;
  bool get visible => _visible;

  // The native side reauthorizes a remembered menu only for the unlocked
  // vault on this phone. Never keep its privileged scene alive in background.
  void restore(String? vaultId) {
    if (_visible || _checking || _loading != null || _dialog != null) return;
    _loading = _load(vaultId, _session);
  }

  Future<void> _load(String? vaultId, int session) async {
    try {
      final state = await _channel.invokeMapMethod<String, Object?>(
        'menuState',
        vaultId,
      );
      if (session != _session || state == null) return;
      _customLength = state['customLength'] as int?;
      _needsSetup = state['needsSetup'] == true && _customLength == null;
      if (state['visible'] == true) {
        _visible = true;
        notifyListeners();
      }
    } on PlatformException {
      // Protected files can be unavailable until the device is unlocked.
    } finally {
      if (session == _session) _loading = null;
    }
  }

  bool isPossiblePrefix(String text) {
    if (text.isEmpty || !isPrintablePassword(text)) return false;
    // Never persist a candidate while the local password settings are loading.
    if (_loading != null) return true;
    if (_needsSetup) return _setupCommand.startsWith(text);
    return _customLength != null && text.length <= _customLength!;
  }

  Future<bool> match(BuildContext context, String query) async {
    cancelLookup();
    final generation = _generation;
    if (_loading != null) await _loading;
    if (generation != _generation || !context.mounted) return false;
    if (_needsSetup && query == _setupCommand) {
      if (ModalRoute.of(context)?.isCurrent != true) return false;
      await _changePassword(context, initial: true);
      // Consume the public command on cancellation too, so it can be typed again.
      return generation == _generation;
    }
    if (query.length != _customLength || !isPossiblePrefix(query)) {
      return false;
    }
    _checking = true;
    try {
      final accepted = await _channel.invokeMethod<bool>('revealMenu', query);
      if (generation != _generation || accepted != true) return false;
      if (!_visible) {
        _visible = true;
        notifyListeners();
      }
      return true;
    } on PlatformException {
      return false;
    } finally {
      if (generation == _generation) _checking = false;
    }
  }

  void cancelLookup() {
    ++_generation;
    if (!_checking) return;
    _checking = false;
    if (!_visible) _concealNative();
  }

  void _concealNative() {
    unawaited(
      _channel.invokeMethod<void>('concealMenu').catchError((Object _) {}),
    );
  }

  void open(BuildContext context) {
    if (_visible) {
      _page.open(
        context,
        (_, _) => AppPrivacyPage(onChangePassword: _changePassword),
      );
    }
  }

  Future<void> _changePassword(
    BuildContext context, {
    bool initial = false,
  }) async {
    if (_dialog != null || (initial ? !_needsSetup : !_visible)) return;
    int? savedLength;
    final dialog = DialogRoute<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ChangePasswordDialog(
        label: '开启密码',
        setupHint: initial
            ? '应用隐藏的开启密码仅保存在这台 iPhone 上。下次在「我的平台」搜索框输入这个密码，即可显示菜单。'
            : null,
        onSave: (current, next) async {
          if (next.trim().isEmpty) throw const FormatException('开启密码不能全为空格。');
          if (next == _setupCommand) {
            throw const FormatException('请勿使用公开的设置命令作为开启密码。');
          }
          final saved = await _channel.invokeMethod<bool>(
            initial ? 'setupMenuPassword' : 'changeMenuPassword',
            {if (!initial) 'current': current, 'next': next},
          );
          if (saved != true) throw const FormatException('未能保存开启密码，请重试。');
          savedLength = next.length;
        },
      ),
    );
    _dialog = dialog;
    final saved = await Navigator.of(context).push(dialog);
    if (!identical(_dialog, dialog)) return;
    _dialog = null;
    if (saved == true && savedLength != null && context.mounted) {
      _customLength = savedLength;
      _needsSetup = false;
      if (initial) {
        _visible = true;
        notifyListeners();
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            initial ? '开启密码已保存在本机。请前往「设置 → 插件 → 应用隐藏」。' : '开启密码已修改。',
          ),
        ),
      );
    }
  }

  void conceal() {
    final active = _visible || _checking || _loading != null || _dialog != null;
    ++_session;
    ++_generation;
    _loading = null;
    _checking = false;
    if (!active) return;
    _visible = false;
    _concealNative();
    final dialog = _dialog;
    _dialog = null;
    ForegroundPluginRoute.removeRoute(dialog);
    _page.close();
    notifyListeners();
  }
}
