import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/accounts/account_editor.dart';
import 'package:keyfolio/accounts/reminders.dart';
import 'package:keyfolio/notes/notes_page.dart';
import 'package:keyfolio/vault/vault.dart';

class _MediaVault extends VaultController {
  @override
  bool get unlocked => true;
  @override
  int sessionGeneration = 0;
}

Future<void> _tap(WidgetTester tester, Finder widget) async {
  await Scrollable.ensureVisible(tester.element(widget), alignment: 0.5);
  await tester.pumpAndSettle();
  await tester.tap(widget);
  await tester.pumpAndSettle();
}

Future<void> _editor(WidgetTester tester, VaultController vault) async {
  await tester.pumpWidget(
    MaterialApp(
      home: AccountEditor(
        vault: vault,
        platform: const VaultPlatform(id: 'p', name: '测试平台'),
        onSave: (_) async {},
      ),
    ),
  );
  await _tap(tester, find.text('添加动态验证码'));
}

void main() {
  testWidgets('相机和图片扫码直接解析密钥，密钥不经过输入框', (tester) async {
    final vault = _MediaVault();
    addTearDown(vault.dispose);
    final calls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(accountChannel, (call) async {
      expect(call.method, 'readQr');
      calls.add(call.arguments as String);
      if (call.arguments == 'camera') {
        return 'https://example.invalid/never-open';
      }
      return 'otpauth://totp/Example?secret=JBSWY3DPEHPK3PXP';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(accountChannel, null));
    await _editor(tester, vault);
    final field = tester.widget<TextField>(
      find.widgetWithText(TextField, '设置密钥或 otpauth 链接'),
    );
    final updates = <String>[];
    field.controller!.addListener(() => updates.add(field.controller!.text));
    await _tap(tester, find.text('拍摄二维码'));
    expect(find.textContaining('没有有效的 TOTP'), findsOneWidget);
    expect(find.textContaining('never-open'), findsNothing);
    await _tap(tester, find.text('从图片导入'));
    expect(find.text('已配置动态验证码'), findsOneWidget);
    expect(calls, ['camera', 'file']);
    expect(updates.where((value) => value.isNotEmpty), isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('扫码结果在锁定后失效，未改动原始输入', (tester) async {
    final vault = _MediaVault();
    addTearDown(vault.dispose);
    final result = Completer<String>();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      accountChannel,
      (call) async => result.future,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(accountChannel, null));
    await _editor(tester, vault);
    final field = find.widgetWithText(TextField, '设置密钥或 otpauth 链接');
    await tester.enterText(field, 'ABCD');
    await _tap(tester, find.text('从图片导入'));
    vault.sessionGeneration++;
    result.complete('otpauth://totp/Example?secret=JBSWY3DPEHPK3PXP');
    await tester.pumpAndSettle();
    expect(find.text('已配置动态验证码'), findsNothing);
    expect(tester.widget<TextField>(field).controller!.text, 'ABCD');
    expect(tester.widget<TextField>(field).enabled, isTrue);
  });

  testWidgets('拒绝麦克风权限后能够返回编辑并重试录音', (tester) async {
    final vault = _MediaVault();
    addTearDown(vault.dispose);
    const voice = MethodChannel('vault/voice');
    final messenger = tester.binding.defaultBinaryMessenger;
    final tokens = <String>{};
    messenger.setMockMethodCallHandler(voice, (call) async {
      expect(call.method, 'record');
      final args = call.arguments as Map;
      expect(args['maxBytes'], VaultVoiceClip.maxBytes);
      tokens.add(args['token'] as String);
      throw PlatformException(code: 'voice_unavailable', message: '麦克风权限已关闭');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(voice, null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: VaultNotesPage(vault: vault)),
      ),
    );
    await _tap(tester, find.byKey(const ValueKey('note-new')));
    final record = find.byKey(const ValueKey('note-record'));
    await _tap(tester, record);
    expect(find.text('麦克风权限已关闭'), findsOneWidget);
    await _tap(tester, record);
    expect(tokens, hasLength(2));
    expect(find.textContaining('结束录音'), findsNothing);
  });
}
