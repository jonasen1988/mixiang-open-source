import 'dart:async';
import 'package:flutter/foundation.dart';
import 'platform_support.dart';
import 'package:flutter/services.dart';

/// Retains a widget tap until the unlocked home screen can handle it.
class ExpiryWidgetLink extends ValueNotifier<bool> {
  ExpiryWidgetLink() : super(false);

  static const channel = OptionalMethodChannel('vault/expiry-widget-link');
  bool _listening = false;

  void start() {
    if (!supportsMobileServices) return;
    _listening = true;
    channel.setMethodCallHandler((call) async {
      if (call.method == 'openRequested') await _take();
    });
    unawaited(_take());
  }

  Future<void> _take() async {
    if (await channel.invokeMethod<bool>('takeRequest') == true && _listening) {
      value = true;
    }
  }

  @override
  void dispose() {
    if (_listening) channel.setMethodCallHandler(null);
    _listening = false;
    super.dispose();
  }
}
