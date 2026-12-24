import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ui/l10n.dart';
import 'reminders.dart';

/// Always use the same secure, expiring clipboard as the account detail screen.
Future<void> copyAccountValue(
  BuildContext context,
  String value,
  String label,
) async {
  String message;
  try {
    await accountChannel.invokeMethod<void>('copy', value);
    message = tr('已复制$label', 'Copied ${label.toLowerCase()}');
  } on PlatformException {
    message = tr('复制失败，请重试', 'Could not copy. Try again.');
  } on MissingPluginException {
    message = tr('此设备无法安全复制', 'Secure copy is unavailable on this device.');
  }
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
}
