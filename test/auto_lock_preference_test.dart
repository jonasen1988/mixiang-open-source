import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/ui/auto_lock_preference.dart';
import 'package:keyfolio/ui/settings.dart';
import 'package:keyfolio/vault/vault.dart';

class _LocalVault extends VaultController {
  _LocalVault(this.localDirectory);
  @override
  final Directory localDirectory;
}

void main() {
  test('自动锁定默认开启，设备独立保存选择，保留同步设置', () async {
    final root = await Directory.systemTemp.createTemp('vault-lock-pref-test-');
    addTearDown(() => root.delete(recursive: true));
    final mac = _LocalVault(Directory('${root.path}/mac'));
    final phone = _LocalVault(Directory('${root.path}/phone'));
    await mac.localDirectory.create();
    final sync = File('${mac.localDirectory.path}/device-settings.json');
    const original = '{"sync":true,"mode":"documents"}';
    await sync.writeAsString(original);

    expect(await loadAutoLockPreference(mac), isTrue);
    await writeAutoLockPreference(mac, false);
    expect(
      await loadAutoLockPreference(_LocalVault(mac.localDirectory)),
      isFalse,
    );
    expect(await loadAutoLockPreference(phone), isTrue);
    expect(await sync.readAsString(), original);
    await writeAutoLockPreference(mac, true);
    expect(await loadAutoLockPreference(mac), isTrue);
    await File(
      '${mac.localDirectory.path}/auto-lock.json',
    ).writeAsString('bad');
    expect(await loadAutoLockPreference(mac), isTrue);
  });

  testWidgets('设置页可以关闭和重新开启自动锁定', (tester) async {
    final vault = VaultController();
    addTearDown(vault.dispose);
    bool enabled = true;
    final saved = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: StatefulBuilder(
              builder: (_, update) => VaultSettings(
                vault: vault,
                autoLockEnabled: enabled,
                onToggleAutoLock: (v) async {
                  update(() => enabled = v);
                  saved.add(v);
                },
                cloudEnabled: false,
                syncing: false,
                syncMessage: '',
                uploadMessage: '',
                fileDownloadFraction: null,
                lastSync: null,
                onToggleCloud: (_) async {},
                onSync: () async {},
                onRestore: () {},
              ),
            ),
          ),
        ),
      ),
    );
    final toggle = find.byKey(const ValueKey('auto-lock-toggle'));
    await tester.ensureVisible(toggle);
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    expect(find.text('已关闭，可手动锁定保险箱。'), findsOneWidget);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    expect(saved, [false, true]);
  });
}
