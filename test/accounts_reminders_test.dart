import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/accounts/reminders.dart';
import 'package:keyfolio/vault/vault.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Android 全天提醒保留本地日历日期，精确时间保留时间戳', () {
    final dates = VaultReminders.entriesFor([
      VaultAccount(
        id: 'example',
        expiresAt: DateTime.utc(2030, 1, 1, 8),
        expiryDateOnly: false,
        assets: [
          VaultAsset(
            id: 'renewal',
            name: '示例',
            expiresAt: DateTime(2028, 2, 29),
            advanceReminder: AssetAdvanceReminder.oneDay,
          ),
        ],
      ),
    ], includeLocalDays: true);
    expect(dates[0].containsKey('localDay'), isFalse);
    expect(dates[1]['localDay'], '2028-03-01');
    expect(dates[2]['localDay'], '2028-02-28');
    expect(dates[2]['advance'], isTrue);
  });
  test('资产可独立提前提醒，使用本地日历天且保留原到期通知', () {
    final date = DateTime(2030, 3, 12);
    final exact = DateTime(2030, 1, 1, 15, 45);
    final entries = VaultReminders.entriesFor([
      VaultAccount(
        id: 'a',
        expiresAt: date,
        assets: [
          VaultAsset(
            id: 'day',
            name: '示例',
            expiresAt: date,
            advanceReminder: AssetAdvanceReminder.sevenDays,
          ),
          VaultAsset(
            id: 'time',
            name: '示例',
            expiresAt: exact.toUtc(),
            expiryDateOnly: false,
            advanceReminder: AssetAdvanceReminder.oneDay,
          ),
          const VaultAsset(
            id: 'missing',
            name: '示例',
            advanceReminder: AssetAdvanceReminder.oneDay,
          ),
        ],
      ),
    ]);
    expect(entries, [
      {'id': 'a', 'time': DateTime(2030, 3, 13, 9).millisecondsSinceEpoch},
      {
        'id': 'a.asset.day',
        'time': DateTime(2030, 3, 13, 9).millisecondsSinceEpoch,
      },
      {
        'id': 'a.asset.day.advance',
        'time': DateTime(2030, 3, 5, 9).millisecondsSinceEpoch,
        'advance': true,
      },
      {'id': 'a.asset.time', 'time': exact.millisecondsSinceEpoch},
      {
        'id': 'a.asset.time.advance',
        'time': DateTime(2029, 12, 31, 15, 45).millisecondsSinceEpoch,
        'advance': true,
      },
    ]);
  });
  test(
    'date-only expires next midnight and notifies next morning without exposing account data',
    () async {
      const id = 'opaque-1';
      final expiry = DateTime(2028, 2, 29);
      expect(expiryBoundary(expiry, dateOnly: true), DateTime(2028, 3, 1));
      MethodCall? invoked;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(accountChannel, (call) async {
        invoked = call;
        return 'authorized';
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(accountChannel, null),
      );
      expect(
        await VaultReminders.reconcile([
          const VaultAccount(id: 'no-date', platform: 'No deadline'),
          VaultAccount(
            id: id,
            platform: 'secret platform',
            password: 'secret password',
            expiresAt: expiry,
          ),
        ], requestPermission: true),
        'authorized',
      );
      expect(invoked!.method, 'reconcile');
      expect(invoked!.arguments, {
        'entries': [
          {'id': id, 'time': DateTime(2028, 3, 1, 9).millisecondsSinceEpoch},
        ],
        'requestPermission': true,
      });
      final exact = DateTime(2028, 2, 29, 17, 12);
      await VaultReminders.reconcile([
        VaultAccount(
          id: id,
          platform: 'secret platform',
          expiresAt: exact,
          expiryDateOnly: false,
        ),
      ]);
      expect(
        (invoked!.arguments['entries'] as List).single['time'],
        exact.millisecondsSinceEpoch,
      );
      await VaultReminders.reconcile([], requestPermission: true);
      expect(invoked!.arguments, {'entries': [], 'requestPermission': false});
    },
  );
}
