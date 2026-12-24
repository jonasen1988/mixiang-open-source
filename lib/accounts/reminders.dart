import 'dart:io' show Platform;

import 'package:flutter/services.dart';

import '../vault/vault.dart';

const accountChannel = MethodChannel('vault/accounts');

DateTime expiryBoundary(DateTime date, {required bool dateOnly}) =>
    dateOnly ? DateTime(date.year, date.month, date.day + 1) : date;

String displayExpiry(DateTime date, {required bool dateOnly}) {
  String two(int n) => n.toString().padLeft(2, '0');
  final day = '${date.year}-${two(date.month)}-${two(date.day)}';
  return dateOnly ? day : '$day ${two(date.hour)}:${two(date.minute)}';
}

class VaultReminders {
  static List<Map<String, Object>> entriesFor(
    Iterable<VaultAccount> accounts, {
    bool includeLocalDays = false,
  }) {
    final entries = <Map<String, Object>>[];
    void add(String id, DateTime? date, bool dateOnly) {
      if (date == null) return;
      final when = dateOnly
          ? DateTime(date.year, date.month, date.day + 1, 9)
          : date;
      entries.add({
        'id': id,
        'time': when.millisecondsSinceEpoch,
        if (includeLocalDays && dateOnly)
          'localDay': displayExpiry(when, dateOnly: true),
      });
    }

    for (final account in accounts) {
      add(account.id, account.expiresAt, account.expiryDateOnly);
      for (final asset in account.assets) {
        final id = '${account.id}.asset.${asset.id}';
        final expiry = asset.expiresAt;
        add(id, expiry, asset.expiryDateOnly);
        if (expiry == null ||
            asset.advanceReminder == AssetAdvanceReminder.none) {
          continue;
        }
        // A calendar day can be 23 or 25 hours at a daylight-saving transition.
        final local = asset.expiryDateOnly ? expiry : expiry.toLocal();
        final when = DateTime(
          local.year,
          local.month,
          local.day - asset.advanceReminder.days,
          asset.expiryDateOnly ? 9 : local.hour,
          asset.expiryDateOnly ? 0 : local.minute,
          asset.expiryDateOnly ? 0 : local.second,
        );
        entries.add({
          'id': '$id.advance',
          'time': when.millisecondsSinceEpoch,
          'advance': true,
          if (includeLocalDays && asset.expiryDateOnly)
            'localDay': displayExpiry(when, dateOnly: true),
        });
      }
    }
    return entries;
  }

  static Future<String> reconcile(
    Iterable<VaultAccount> accounts, {
    bool requestPermission = false,
  }) async {
    final entries = entriesFor(accounts, includeLocalDays: Platform.isAndroid);
    return await accountChannel.invokeMethod<String>('reconcile', {
          'entries': entries,
          'requestPermission': requestPermission && entries.isNotEmpty,
        }) ??
        'unavailable';
  }

  static Future<String> permissionStatus() async =>
      await accountChannel.invokeMethod<String>('permission') ?? 'unavailable';
}
