import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:keyfolio/main.dart';
import 'package:keyfolio/vault/vault.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Windows creates and reopens an isolated encrypted vault',
    (tester) async {
      final temp = await Directory.systemTemp.createTemp(
        'mixiang-windows-smoke-',
      );
      final controllers = <VaultController>[];
      VaultController openLocalVault() {
        final controller = VaultController(
          channel: WindowsVaultServices(dataDirectory: temp),
        );
        controllers.add(controller);
        return controller;
      }

      Future<void> waitFor(Finder finder) async {
        final deadline = DateTime.now().add(const Duration(seconds: 90));
        while (finder.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(finder, findsWidgets);
      }

      Future<void> tap(Finder finder) async {
        await waitFor(finder);
        await tester.ensureVisible(finder);
        await tester.pump(const Duration(milliseconds: 350));
        await tester.tap(finder);
        await tester.pump();
      }

      const password = 'local-smoke-4728';
      const platformName = 'Windows-Smoke-Platform';
      try {
        final initial = openLocalVault();
        await tester.pumpWidget(KeyfolioApp(vault: initial));
        await waitFor(find.text('创建个人保险箱'));
        expect(
          tester.widget<MaterialApp>(find.byType(MaterialApp)).title,
          '秘箱',
        );
        await tester.enterText(find.byType(TextField).at(0), password);
        await tester.enterText(find.byType(TextField).at(1), password);
        await tap(find.text('创建保险箱'));
        await tap(find.text('我已保存，打开保险箱'));
        await tap(find.byKey(const ValueKey('add-platform')));
        final platformNameField = find.byKey(const ValueKey('platform-name'));
        await waitFor(platformNameField);
        await tester.enterText(platformNameField, platformName);
        await tap(find.byKey(const ValueKey('save-platform')));
        await waitFor(find.text('该平台还没有账户'));
        expect(initial.platforms.single.name, platformName);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        initial.lock();
        final file = File.fromUri(temp.uri.resolve('vault-v1.json'));
        final serialized = await file.readAsString();
        expect(serialized, isNotEmpty);
        expect(serialized, isNot(contains(password)));
        expect(serialized, isNot(contains(platformName)));

        final reopened = openLocalVault();
        await tester.pumpWidget(KeyfolioApp(vault: reopened));
        await waitFor(find.text('解锁保险箱'));
        expect(reopened.unlocked, isFalse);
        await tester.enterText(find.byType(TextField).first, password);
        await tap(find.text('解锁'));
        await waitFor(find.text(platformName));
        expect(reopened.unlocked, isTrue);
        expect(reopened.platforms.single.name, platformName);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        for (final controller in controllers) {
          controller.dispose();
        }
        await temp.delete(recursive: true);
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
    skip: !Platform.isWindows,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
