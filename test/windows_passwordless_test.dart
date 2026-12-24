import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/vault/vault.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('vault/windows');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('Windows 免密密钥只经系统凭据桥保存，可替换和重复清除', () async {
    final directory = await Directory.systemTemp.createTemp('mixiang-device-');
    addTearDown(() => directory.delete(recursive: true));
    final bridge = WindowsVaultServices(dataDirectory: directory);
    Uint8List? credential;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'passwordlessSave':
          credential = call.arguments as Uint8List;
          expect(credential, hasLength(32));
          return null;
        case 'passwordlessRead':
          expect(call.arguments, isNull);
          return credential;
        case 'passwordlessClear':
          expect(call.arguments, isNull);
          credential = null;
          return null;
        default:
          fail('Unexpected method: ${call.method}');
      }
    });
    expect(await bridge.invokeMethod<String>('passwordlessRead'), isNull);
    for (final byte in [11, 23]) {
      final key = base64.encode(List.filled(32, byte));
      await bridge.invokeMethod<void>('passwordlessSave', {'key': key});
      expect(credential, List.filled(32, byte));
      expect(await bridge.invokeMethod<String>('passwordlessRead'), key);
    }
    await bridge.invokeMethod<void>('passwordlessClear');
    await bridge.invokeMethod<void>('passwordlessClear');
    expect(await bridge.invokeMethod<String>('passwordlessRead'), isNull);
    expect(directory.listSync(), isEmpty);
  });

  test('Windows 拒绝无效密钥并将凭据管理器错误反馈给保险箱', () async {
    const bridge = WindowsVaultServices();
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'passwordlessRead') return Uint8List(31);
      throw PlatformException(code: 'passwordless_denied');
    });
    for (final key in [null, 'bad', '%' * 44, base64.encode(Uint8List(31))]) {
      await expectLater(
        bridge.invokeMethod<void>('passwordlessSave', {'key': key}),
        throwsA(isA<VaultException>()),
      );
    }
    expect(calls, isEmpty);
    await expectLater(
      bridge.invokeMethod<String>('passwordlessRead'),
      throwsA(isA<VaultException>()),
    );
    await expectLater(
      bridge.invokeMethod<void>('passwordlessSave', {
        'key': base64.encode(Uint8List(32)),
      }),
      throwsA(isA<PlatformException>()),
    );
    await expectLater(
      bridge.invokeMethod<void>('passwordlessClear'),
      throwsA(isA<PlatformException>()),
    );
    expect(calls, [
      'passwordlessRead',
      'passwordlessSave',
      'passwordlessClear',
    ]);
  });
}
