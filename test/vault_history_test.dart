import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/ui/l10n.dart';
import 'package:keyfolio/ui/vault_health.dart';
import 'package:keyfolio/vault/vault.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final platform = VaultPlatform(
    id: VaultPlatform.newId(),
    name: 'Sample Platform',
  );
  final id = VaultAccount.newId();
  final asset = VaultAsset(
    id: VaultAsset.newId(),
    name: 'Sensitive title',
    notes: 'vault-asset-notes',
    expiresAt: DateTime(2040, 1, 1),
    advanceReminder: AssetAdvanceReminder.sevenDays,
  );
  VaultAccount account(
    String password, {
    List<VaultAsset> assets = const [],
    String? otp,
  }) => VaultAccount(
    id: id,
    platformId: platform.id,
    label: 'History demo',
    username: 'example',
    password: password,
    assets: assets,
    otpauthUri: otp,
  );

  late VaultController vault;
  late Directory root;
  late Map<String, String> files;
  String? backup;

  Future<VaultController> device(String name) async {
    final channel = MethodChannel('vault/history-test/$name');
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'dataDirectory':
          return '${root.path}/$name';
        case 'derivePasswordKey':
          return base64Encode(
            List.filled(32, call.arguments['password'] == 'master' ? 3 : 4),
          );
        case 'folderRead':
          return files;
        case 'folderWrite':
          files.addAll((call.arguments['entries'] as Map).cast());
          return null;
        case 'backupExport':
          backup = call.arguments['payload'] as String;
          return true;
        default:
          throw MissingPluginException(call.method);
      }
    });
    final result = VaultController(channel: channel);
    addTearDown(() {
      result.dispose();
      messenger.setMockMethodCallHandler(channel, null);
    });
    await result.initialize();
    return result;
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('history-test-');
    addTearDown(() => root.delete(recursive: true));
    files = {};
    vault = await device('local');
    await vault.setup('master');
    await vault.savePlatform(platform);
    await vault.saveAccount(account('old-credential', assets: [asset]));
  });

  File localFile() => File('${vault.localDirectory.path}/vault-v1.json');
  Matcher getRejected() => throwsA(isA<VaultException>());

  test(
    'encrypted device-only history, lock, recovery, stale and wrong-password checks',
    () async {
      await vault.saveAccount(account('current-password', otp: 'new-otp'));
      final disk = await localFile().readAsString();
      final sealed = jsonDecode(disk)['recoveryArchive'] as String;
      for (final token in [
        'old-credential',
        'current-password',
        'new-otp',
        'vault-asset-notes',
        'Sensitive title',
        'History demo',
      ]) {
        expect(disk, isNot(contains(token)));
      }
      await vault.exportBackupFile();
      expect(backup, isNot(contains(sealed)));
      expect(backup, isNot(contains('recoveryArchive')));
      await vault.syncFolder();
      expect(jsonEncode(files), isNot(contains(sealed)));
      final peer = await device('peer');
      await peer.bootstrapFromFolder();
      await peer.unlock('master');
      expect(peer.recoveryEntries, isEmpty);
      final original = vault.recoveryEntries.first;
      vault.lock();
      expect(vault.recoveryEntries, isEmpty);
      await vault.unlock('master');
      await expectLater(
        vault.restoreHistoryEntry(original, 'master'),
        getRejected(),
      );
      final saved = vault.recoveryEntries.singleWhere((e) => e.isPassword);
      final deleted = vault.recoveryEntries.singleWhere((e) => !e.isPassword);
      expect(saved.localEdit, isTrue);
      expect(
        deleted.expiredAt(deleted.createdAt.add(const Duration(days: 30))),
        isTrue,
      );
      expect(
        deleted.expiredAt(deleted.createdAt.add(const Duration(days: 29))),
        isFalse,
      );
      final initial = vault.accounts.single;
      await expectLater(
        vault.restoreHistoryEntry(saved, 'wrong', baseline: initial),
        getRejected(),
      );
      expect(vault.accounts.single.password, 'current-password');
      await vault.saveAccount(account('current-password', otp: 'updated-otp'));
      await expectLater(
        vault.restoreHistoryEntry(saved, 'master', baseline: initial),
        getRejected(),
      );
      await vault.restoreHistoryEntry(deleted, 'master');
      expect(vault.accounts.single.password, 'current-password');
      expect(vault.accounts.single.assets.single.notes, asset.notes);
      expect(
        vault.accounts.single.assets.single.advanceReminder,
        asset.advanceReminder,
      );
      await vault.restoreHistoryEntry(
        saved,
        'master',
        baseline: vault.accounts.single,
      );
      expect(vault.accounts.single.password, 'old-credential');
      expect(vault.accounts.single.otpauthUri, 'updated-otp');
      expect(vault.accounts.single.assets.single.id, asset.id);
      expect(vault.recoveryEntries.single.isPassword, isTrue);
      await vault.restoreHistoryEntry(
        vault.recoveryEntries.single,
        'master',
        baseline: vault.accounts.single,
      );
      expect(vault.accounts.single.password, 'current-password');
    },
  );

  test(
    'platform and account restore after a peer deletion requires original parent, never overwrites',
    () async {
      await vault.syncFolder();
      final peer = await device('peer');
      await peer.bootstrapFromFolder();
      await peer.unlock('master');
      await peer.deleteAccount(id);
      await peer.deletePlatform(platform.id);
      await peer.syncFolder();
      await vault.syncFolder();
      expect(vault.accounts, isEmpty);
      expect(vault.recoveryEntries, hasLength(2));
      final removed = vault.recoveryEntries.singleWhere(
        (e) => e.kind == VaultHistoryKind.account,
      );
      expect(removed.localEdit, isFalse);
      final parent = vault.recoveryEntries.singleWhere(
        (e) => e.kind == VaultHistoryKind.platform,
      );
      await expectLater(
        vault.restoreHistoryEntry(removed, 'master'),
        getRejected(),
      );
      await vault.restoreHistoryEntry(parent, 'master');
      await vault.restoreHistoryEntry(removed, 'master');
      expect(vault.accounts.single.assets.single.notes, asset.notes);
      expect(vault.recoveryEntries, isEmpty);
      await vault.syncFolder();
      await peer.syncFolder();
      expect(peer.accounts.single.assets.single.id, asset.id);
      await vault.deleteAccount(id);
      await vault.saveAccount(account('replacement'));
      await expectLater(
        vault.restoreHistoryEntry(vault.recoveryEntries.single, 'master'),
        getRejected(),
      );
      expect(vault.accounts.single.password, 'replacement');
      await expectLater(
        vault.purgeHistoryEntry(vault.recoveryEntries.single, 'wrong'),
        getRejected(),
      );
      await vault.purgeHistoryEntry(vault.recoveryEntries.single, 'master');
      expect(vault.recoveryEntries, isEmpty);
    },
  );

  test(
    'retain last five per account, disabling clears passwords without losing deleted assets',
    () async {
      for (var i = 0; i < 8; i++) {
        await vault.saveAccount(account('password-$i'));
      }
      expect(vault.recoveryEntries.where((e) => e.isPassword), hasLength(5));
      await vault.restoreHistoryEntry(
        vault.recoveryEntries.lastWhere((e) => e.isPassword),
        'master',
        baseline: vault.accounts.single,
      );
      expect(vault.accounts.single.password, 'password-2');
      await expectLater(
        vault.setPasswordHistory(false, 'wrong'),
        getRejected(),
      );
      expect(vault.passwordHistoryEnabled, isTrue);
      await vault.setPasswordHistory(false, 'master');
      expect(vault.recoveryEntries.single.kind, VaultHistoryKind.asset);
      vault.lock();
      await vault.unlock('master');
      expect(vault.passwordHistoryEnabled, isFalse);
      await vault.saveAccount(account('changed'));
      expect(vault.recoveryEntries.single.kind, VaultHistoryKind.asset);
      await vault.setPasswordHistory(true, 'master');
      await vault.saveAccount(account('changed-again'));
      expect(vault.recoveryEntries.where((e) => e.isPassword), hasLength(1));
      await vault.deleteAccount(id);
      expect(vault.recoveryEntries.where((e) => e.isPassword), isEmpty);
    },
  );

  test(
    'tampering with local history cannot expose secrets or block unlock',
    () async {
      await vault.deleteAccount(id);
      vault.lock();
      final disk = jsonDecode(await localFile().readAsString()) as Map;
      disk['recoveryArchive'] = base64Encode(List.filled(96, 1));
      await localFile().writeAsString(jsonEncode(disk));
      final fresh = await device('local');
      await fresh.unlock('master');
      expect(fresh.platforms.single.name, platform.name);
      expect(fresh.historyUnavailable, isTrue);
      expect(fresh.recoveryEntries, isEmpty);
      await expectLater(fresh.resetDamagedHistory('wrong'), getRejected());
      await fresh.resetDamagedHistory('master');
      expect(fresh.historyUnavailable, isFalse);
      expect(fresh.passwordHistoryEnabled, isFalse);
    },
  );

  test(
    'account checks return IDs only and handle missing links, chains, cycles, and empty passwords',
    () {
      VaultAccount row(
        String id, {
        String? link,
        String password = '',
        String? otp,
      }) => VaultAccount(
        id: id,
        platformId: 'site-$id',
        loginAccountId: link,
        password: password,
        otpauthUri: otp,
      );
      final report = checkVaultAccounts([
        row('x', password: 'weak'),
        row('y', password: 'weak', otp: 'secret-otp'),
        row('z', password: 'new-long-password'),
        row('empty'),
        row('social', link: 'x'),
        row('cycleA', link: 'cycleB'),
        row('cycleB', link: 'cycleA'),
        row('missing', link: 'unknown'),
        row('chain', link: 'missing'),
        const VaultAccount(id: 'copy', label: '账户（冲突副本）'),
        const VaultAccount(id: 'reviewed', label: '账户（冲突副本）已确认'),
      ]);
      expect(report[VaultCheck.conflictCopy], ['copy']);
      expect(report[VaultCheck.short], ['x', 'y']);
      expect(report[VaultCheck.reused], ['x', 'y']);
      expect(report[VaultCheck.noTwoFactor], ['x', 'z']);
      expect(report[VaultCheck.invalidLink], [
        'cycleA',
        'cycleB',
        'missing',
        'chain',
      ]);
      expect(report.toString(), isNot(contains('weak')));
      expect(report.toString(), isNot(contains('secret-otp')));
    },
  );

  testWidgets('history stays masked and restore requests the master password', (
    tester,
  ) async {
    await tester.runAsync(() => vault.saveAccount(account('current-password')));
    await tester.pumpWidget(MaterialApp(home: VaultHealthPage(vault: vault)));
    await tester.pumpAndSettle();
    await tester.tap(find.text(tr('密码历史', 'Passwords')));
    await tester.pumpAndSettle();
    expect(find.textContaining('old-credential'), findsNothing);
    expect(find.textContaining('current-password'), findsNothing);
    expect(find.textContaining('History demo'), findsOneWidget);
    await tester.tap(find.text(tr('恢复', 'Restore')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('history-master')), findsOneWidget);
    expect(vault.accounts.single.password, 'current-password');
    await tester.tap(find.text(tr('取消', 'Cancel')));
    await tester.pumpAndSettle();
    vault.lock();
    await tester.pumpAndSettle();
    expect(find.textContaining('History demo'), findsNothing);
  });
}
