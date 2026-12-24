import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/ui/home.dart';
import 'package:keyfolio/vault/vault.dart';

class _MigrationVault extends VaultController {
  _MigrationVault(this.localDirectory, this.gate, this.issue);

  @override
  final Directory localDirectory;
  final Completer<void>? gate;
  final VaultException? issue;
  final attempts = <String>[];
  bool hasUnseenChange = false;
  int metadataChecks = 0;

  @override
  Future<bool> hasIncomingDocuments() async {
    metadataChecks++;
    return hasUnseenChange;
  }

  @override
  bool get unlocked => true;

  @override
  Future<void> syncDocuments() async {
    attempts.add('documents');
    await gate?.future;
    if (issue != null) throw issue!;
    hasUnseenChange = false;
  }

  @override
  Future<void> stageICloudReplacement() async {
    attempts.add('switch');
  }

  @override
  Future<({int total, int ready, bool discovering, int downloading})>
  documentsDownloadStatus() async =>
      (total: 4, ready: 1, discovering: false, downloading: 2);

  @override
  Future<({bool isCloud, bool? uploaded})> documentsStatus() async =>
      (isCloud: true, uploaded: true);
}

Future<({_MigrationVault vault, File prefs})> _home(
  WidgetTester tester, {
  required Map<String, dynamic> settings,
  bool openedFromICloud = false,
  Completer<void>? gate,
  VaultException? issue,
}) async {
  final dir = Directory.systemTemp.createTempSync('keyfolio-sync-prefs-test-');
  addTearDown(() => dir.deleteSync(recursive: true));
  final prefs = File('${dir.path}/device-settings.json')
    ..writeAsStringSync(jsonEncode(settings));
  final vault = _MigrationVault(dir, gate, issue);
  addTearDown(vault.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: VaultHome(
        vault: vault,
        onLock: () {},
        openedFromICloud: openedFromICloud,
      ),
    ),
  );
  return (vault: vault, prefs: prefs);
}

Map<String, dynamic> _settings(File file) =>
    jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;

Future<void> _until(WidgetTester tester, bool Function() observed) async {
  await tester.pump();
  final elapsed = Stopwatch()..start();
  while (!observed() && elapsed.elapsed < const Duration(seconds: 5)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
  expect(observed(), isTrue);
}

Future<void> _tapSetting(WidgetTester tester, Finder control) async {
  await Scrollable.ensureVisible(tester.element(control), alignment: 0.5);
  await tester.pump();
  final visible = control.hitTestable();
  expect(visible, findsOneWidget);
  await tester.tap(visible);
}

Future<void> _openSettings(WidgetTester tester) async {
  await tester.tap(find.text('设置').first);
  await tester.pump();
}

void main() {
  for (final source in ['cloudKit', 'folder', null]) {
    testWidgets('启用的旧来源 $source 直接同步到 iCloud，保留旧偏好直至成功', (tester) async {
      final old = {
        'sync': true,
        'mode': source,
        'syncPreferenceVersion': 2,
        'lastSync': '2025-01-01T01:00:00Z',
      };
      final gate = Completer<void>();
      final fixture = await _home(tester, settings: old, gate: gate);
      await _until(tester, () => fixture.vault.attempts.isNotEmpty);
      expect(fixture.vault.attempts, ['documents']);
      expect(_settings(fixture.prefs), old);
      await _openSettings(tester);
      expect(find.text('iCloud 同步'), findsOneWidget);
      expect(find.text('更改同步位置'), findsNothing);
      await tester.pump(const Duration(seconds: 2));
      final progress = tester.widget<LinearProgressIndicator>(
        find.byWidgetPredicate(
          (w) => w is LinearProgressIndicator && w.semanticsLabel == '同步进度',
        ),
      );
      expect(progress.value, 0.25);
      expect(find.textContaining('1 / 4'), findsOneWidget);
      gate.complete();
      await _until(
        tester,
        () => _settings(fixture.prefs)['mode'] == 'documents',
      );
      expect(_settings(fixture.prefs)['sync'], isTrue);
      expect(
        DateTime.parse(_settings(fixture.prefs)['lastSync'] as String).year,
        isNot(2025),
      );
      expect(find.textContaining('iCloud 已确认上传'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('开关直接启用唯一的同步方式，关闭后保留本机', (tester) async {
    final fixture = await _home(
      tester,
      settings: {'sync': false, 'mode': 'folder'},
    );
    await _openSettings(tester);
    final toggle = find.byKey(const ValueKey('icloud-sync-toggle'));
    expect(fixture.vault.attempts, isEmpty);
    await _tapSetting(tester, toggle);
    await _until(tester, () => _settings(fixture.prefs)['lastSync'] != null);
    expect(find.byType(AlertDialog), findsNothing);
    expect(fixture.vault.attempts, ['documents']);
    final now = find.byKey(const ValueKey('icloud-sync-now'));
    await _until(tester, () => tester.widget<ListTile>(now).onTap != null);
    await _tapSetting(tester, now);
    await _until(tester, () => fixture.vault.attempts.length == 2);
    await _until(
      tester,
      () => tester.widget<SwitchListTile>(toggle).onChanged != null,
    );
    await _tapSetting(tester, toggle);
    await _until(tester, () => _settings(fixture.prefs)['sync'] == false);
    expect(now, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('主动打开 iCloud 库时替换旧关闭偏好，记住新库来源', (tester) async {
    final gate = Completer<void>();
    final fixture = await _home(
      tester,
      settings: {
        'sync': false,
        'mode': 'folder',
        'lastSync': '2025-01-01T01:00:00Z',
      },
      gate: gate,
      openedFromICloud: true,
    );
    await _until(tester, () => fixture.vault.attempts.isNotEmpty);
    final saved = _settings(fixture.prefs);
    expect(saved['sync'], isTrue);
    expect(saved['mode'], 'documents');
    expect(saved['lastSync'], isNull);
    gate.complete();
    await _until(tester, () => _settings(fixture.prefs)['lastSync'] != null);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('延迟到达的 iCloud 版本在解锁时自动重读，上传回执不会再次触发写入', (tester) async {
    final fixture = await _home(tester, settings: {'sync': true});
    final vault = fixture.vault;
    await _until(tester, () => _settings(fixture.prefs)['lastSync'] != null);
    await _openSettings(tester);
    final now = find.byKey(const ValueKey('icloud-sync-now'));
    // The rename is externally observable before its Future resumes the app
    // and releases the in-flight sync. Advance fake time only once that UI is idle.
    await _until(tester, () => tester.widget<ListTile>(now).onTap != null);
    await tester.pump(const Duration(seconds: 4));
    expect(vault.attempts, ['documents']);
    vault.hasUnseenChange = true;
    await tester.pump(const Duration(seconds: 4));
    await _until(tester, () => vault.attempts.length == 2);
    await _until(tester, () => !vault.hasUnseenChange);
    await _until(tester, () => tester.widget<ListTile>(now).onTap != null);
    await tester.pump(const Duration(seconds: 8));
    expect(vault.attempts, ['documents', 'documents']);
    expect(vault.metadataChecks, greaterThan(0));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final foreign in [true, false]) {
    testWidgets('异库可明确确认后切换，临时错误只允许重试 (foreign=$foreign)', (tester) async {
      final old = {'sync': true, 'mode': 'cloudKit'};
      final fixture = await _home(
        tester,
        settings: old,
        issue: foreign
            ? const VaultException('另一个库', code: 'foreign_vault')
            : const VaultException('网络暂不可用', code: 'offline'),
      );
      await _until(tester, () => fixture.vault.attempts.isNotEmpty);
      await _openSettings(tester);
      expect(_settings(fixture.prefs), old);
      final use = find.text('使用 iCloud 里的保险箱');
      expect(use, foreign ? findsOneWidget : findsNothing);
      if (foreign) {
        await tester.ensureVisible(use);
        await tester.pump();
        await tester.tap(use);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.textContaining('加密备份保留'), findsOneWidget);
        await tester.tap(find.text('取消'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(fixture.vault.attempts, ['documents']);
        await tester.tap(use);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.tap(find.text('继续'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(fixture.vault.attempts, ['documents', 'switch']);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
