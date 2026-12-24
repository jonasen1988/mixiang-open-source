import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/accounts/account_details.dart';
import 'package:keyfolio/accounts/account_editor.dart';
import 'package:keyfolio/accounts/asset_fields.dart';
import 'package:keyfolio/accounts/reminders.dart';
import 'package:keyfolio/accounts/totp.dart';
import 'package:keyfolio/ui/style.dart';
import 'package:keyfolio/vault/vault.dart';

void main() {
  const platform = VaultPlatform(id: 'platform', name: '示例平台');

  testWidgets(
    'edits assets in one account while retaining its platform and TOTP',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(900, 1900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const keyUri = 'otpauth://totp/Test?secret=JBSWY3DPEHPK3PXP';
      final account = VaultAccount(
        id: 'account-a',
        platformId: platform.id,
        platform: platform.name,
        username: '个人账户',
        otpauthUri: keyUri,
        assets: [
          VaultAsset(
            id: 'kept',
            name: '原有权益',
            type: ' 旧分类 ',
            identifier: ' 编号-1 ',
            expiresAt: DateTime(2030, 4, 8),
          ),
          const VaultAsset(id: 'removed', name: '已使用的券'),
        ],
      );
      VaultAccount? saved;
      await tester.pumpWidget(
        MaterialApp(
          theme: vaultTheme(),
          home: AccountEditor(
            platform: platform,
            account: account,
            onClose: () {},
            onSave: (a) async {
              saved = a;
            },
          ),
        ),
      );
      expect(find.text('所属平台 · 示例平台'), findsOneWidget);
      expect(find.widgetWithText(TextFormField, '平台名称'), findsNothing);
      final old = find.text('原有权益');
      await tester.ensureVisible(old);
      await tester.tap(old);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('asset-type-kept')), findsNothing);
      expect(find.byKey(const ValueKey('asset-identifier-kept')), findsNothing);
      final legacyNotes = find.widgetWithText(TextFormField, '资产备注');
      await tester.ensureVisible(legacyNotes);
      await tester.enterText(legacyNotes, '已更新的备注');
      final remove = find.descendant(
        of: find.byKey(const ValueKey('removed')),
        matching: find.byTooltip('移除资产'),
      );
      await tester.ensureVisible(remove);
      await tester.tap(remove);
      await tester.pumpAndSettle();

      final add = find.byKey(const ValueKey('account-add-asset'));
      await tester.ensureVisible(add);
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextFormField, '资产名称'), findsNWidgets(2));
      final name = find.widgetWithText(TextFormField, '资产名称').last;
      await tester.ensureVisible(name);
      await tester.enterText(name, '礼品券');
      expect(find.text('添加分类或编号'), findsNothing);
      expect(find.widgetWithText(TextFormField, '编号（选填）'), findsNothing);
      expect(find.widgetWithText(TextFormField, '分类（选填）'), findsNothing);
      final dateButton = find.text('设置到期日期').last;
      await tester.ensureVisible(dateButton);
      await tester.tap(dateButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      final reminder = find
          .byType(DropdownButtonFormField<AssetAdvanceReminder>)
          .last;
      await tester.ensureVisible(reminder);
      await tester.tap(reminder);
      await tester.pumpAndSettle();
      await tester.tap(find.text('提前 7 天').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('account-save')));
      await tester.pumpAndSettle();
      expect(saved?.platformId, platform.id);
      expect(saved?.platform, platform.name);
      expect(saved?.otpauthUri, keyUri);
      final assets = saved!.assets;
      expect(assets.map((a) => a.name), ['原有权益', '礼品券']);
      expect(assets[0].id, 'kept');
      expect(assets[0].type, ' 旧分类 ');
      expect(assets[0].identifier, ' 编号-1 ');
      expect(assets[0].notes, '已更新的备注');
      expect(assets[0].expiresAt, DateTime(2030, 4, 8));
      expect(assets[0].advanceReminder, AssetAdvanceReminder.none);
      expect(assets[1].id, isNot(anyOf('kept', 'removed')));
      expect(assets[1].identifier, isEmpty);
      expect(assets[1].type, isEmpty);
      expect(assets[1].expiresAt, isNotNull);
      expect(assets[1].advanceReminder, AssetAdvanceReminder.sevenDays);
      await tester.pumpWidget(
        MaterialApp(
          theme: vaultTheme(),
          home: AccountDetails(
            account: saved!,
            platform: platform,
            onEdit: () {},
            onDelete: () {},
          ),
        ),
      );
      expect(find.text('账户资产'), findsOneWidget);
      expect(find.text(' 编号-1 '), findsNothing);
      expect(find.text(' 旧分类 '), findsNothing);
      expect(find.text('已更新的备注'), findsOneWidget);
      expect(find.text('礼品券'), findsOneWidget);
      expect(find.text('提前 7 天'), findsOneWidget);
      expect(find.text('已使用的券'), findsNothing);
      expect(find.byTooltip('复制编号'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('旧资产隐藏分类和编号并保留原值', (tester) async {
    const old = VaultAsset(id: 'legacy', name: '卡片', type: ' 原分类 ');
    final draft = AssetDraft.fromAsset(old)..expanded = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AssetFields(draft: draft, onRemove: () {}),
          ),
        ),
      ),
    );
    expect(find.text('添加分类或编号'), findsNothing);
    expect(find.widgetWithText(TextFormField, '分类（选填）'), findsNothing);
    expect(find.widgetWithText(TextFormField, '编号（选填）'), findsNothing);
    expect(draft.toAsset().type, old.type);
    expect(draft.toAsset().identifier, isEmpty);
    final numbered = AssetDraft.fromAsset(
      const VaultAsset(id: 'code', name: '许可证', identifier: ' 00003-A '),
    );
    expect(numbered.toAsset().identifier, ' 00003-A ');
  });

  testWidgets(
    'switching accounts on a platform switches the active TOTP credential',
    (tester) async {
      const firstUri =
          'otpauth://totp/One?secret=JBSWY3DPEHPK3PXP&period=86400';
      const secondUri =
          'otpauth://totp/Two?secret=GEZDGNBVGY3TQOJQ&digits=8&period=86400';
      String formatted(String uri) {
        final code = TotpCredential.parse(uri).codeAt(DateTime.now());
        return '${code.substring(0, code.length ~/ 2)} ${code.substring(code.length ~/ 2)}';
      }

      Widget open(String id, String uri) => MaterialApp(
        home: AccountDetails(
          platform: platform,
          account: VaultAccount(
            id: id,
            platformId: platform.id,
            username: id,
            otpauthUri: uri,
          ),
          onEdit: () {},
          onDelete: () {},
        ),
      );
      await tester.pumpWidget(open('account-1', firstUri));
      expect(find.text(formatted(firstUri)), findsOneWidget);
      await tester.pumpWidget(open('account-2', secondUri));
      expect(find.text(formatted(firstUri)), findsNothing);
      expect(find.text(formatted(secondUri)), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test(
    'two accounts can share asset IDs without sharing notification identities',
    () {
      final date = DateTime(2030, 3, 5);
      final exact = DateTime(2030, 3, 3, 12, 45);
      final sameAsset = VaultAsset(
        id: 'asset-a',
        name: '私人资产',
        notes: '隐私',
        expiresAt: date,
      );
      final other = VaultAsset(
        id: 'asset-b',
        name: '其他资产',
        expiresAt: exact,
        expiryDateOnly: false,
      );
      final accounts = [
        VaultAccount(
          id: 'account-a',
          platformId: platform.id,
          assets: [sameAsset, other],
        ),
        VaultAccount(
          id: 'account-b',
          platformId: platform.id,
          assets: [sameAsset],
          expiresAt: exact,
          expiryDateOnly: false,
        ),
      ];
      final dateOnlyNotice = DateTime(2030, 3, 6, 9).millisecondsSinceEpoch;
      expect(VaultReminders.entriesFor(accounts), [
        {'id': 'account-a.asset.asset-a', 'time': dateOnlyNotice},
        {'id': 'account-a.asset.asset-b', 'time': exact.millisecondsSinceEpoch},
        {'id': 'account-b', 'time': exact.millisecondsSinceEpoch},
        {'id': 'account-b.asset.asset-a', 'time': dateOnlyNotice},
      ]);
    },
  );
}
