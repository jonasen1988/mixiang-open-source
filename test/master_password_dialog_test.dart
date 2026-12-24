import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/ui/settings.dart';
import 'package:keyfolio/vault/vault.dart';

class _Passwords extends VaultController {
  String password = 'old';
  int changes = 0;
  @override
  bool get unlocked => true;
  @override
  Future<void> changeMasterPassword(
    String currentPassword,
    String newPassword,
  ) async {
    if (currentPassword != password) throw const VaultException('当前主密码不正确。');
    password = newPassword;
    changes++;
  }
}

void main() {
  testWidgets('设置验证旧主密码和两次新密码，接受单个字符并同步', (tester) async {
    final vault = _Passwords();
    int syncs = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: VaultSettings(
              vault: vault,
              cloudEnabled: true,
              syncing: false,
              syncMessage: '',
              uploadMessage: '',
              fileDownloadFraction: null,
              lastSync: null,
              onToggleCloud: (_) async {},
              onSync: () async {
                syncs++;
              },
              onRestore: () {},
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('change-master-password')));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(3));
    final save = find.widgetWithText(FilledButton, '保存');
    await tester.enterText(fields.at(0), 'wrong');
    await tester.enterText(fields.at(1), 'a');
    await tester.enterText(fields.at(2), 'b');
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('两次输入的新主密码不一致。'), findsOneWidget);
    await tester.enterText(fields.at(2), 'a');
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('当前主密码不正确。'), findsOneWidget);
    expect(vault.changes, 0);
    expect(syncs, 0);
    await tester.enterText(fields.at(0), 'old');
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(vault.password, 'a');
    expect(vault.changes, 1);
    expect(syncs, 1);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    vault.dispose();
  });
}
