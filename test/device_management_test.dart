import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/vault/vault.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('vault/apple');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late VaultController vault;
  late String identity, registry;
  late int writes;

  setUp(() async {
    final temp = await Directory.systemTemp.createTemp('devices_test');
    addTearDown(() => temp.delete(recursive: true));
    identity = 'phone';
    registry = '';
    writes = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'dataDirectory':
          return temp.path;
        case 'derivePasswordKey':
          return base64Encode(
            List.filled(32, call.arguments['password'] == 'demo' ? 1 : 2),
          );
        case 'deviceList':
          return {
            'id': identity,
            'label': 'Example $identity',
            'value': registry,
          };
        case 'deviceWrite':
          expect(call.arguments['previous'], registry);
          registry = call.arguments['value'];
          writes++;
          return null;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    vault = VaultController(channel: channel);
    addTearDown(vault.dispose);
    await vault.initialize();
    await vault.setup('demo');
  });

  test('授权默认关闭，启用、授予和移除验证主密码，旧码不可重放', () async {
    final original = await vault.deviceList();
    expect(original.enabled, isFalse);
    await expectLater(
      vault.updateDevices(original, 'wrong', enabled: true),
      throwsA(isA<VaultException>()),
    );
    expect(writes, 0);
    await vault.updateDevices(original, 'demo', enabled: true);
    expect(registry, isNot(contains('phone')));
    final owner = await vault.deviceList();
    expect(owner.trusted, isTrue);
    identity = 'laptop';
    final laptop = await vault.deviceList();
    expect(laptop.trusted, isFalse);
    if (Platform.isMacOS || Platform.isIOS) {
      await expectLater(
        vault.syncDocuments(),
        throwsA(
          isA<VaultException>().having(
            (e) => e.code,
            'code',
            'device_not_authorized',
          ),
        ),
      );
    }
    final qr = await vault.deviceRequest();
    expect(qr, isNot(contains('laptop')));
    await expectLater(vault.inspectRequest(qr), throwsA(isA<VaultException>()));
    identity = 'phone';
    await expectLater(
      vault.inspectRequest('MX1.invalid'),
      throwsA(isA<VaultException>()),
    );
    final request = await vault.inspectRequest(qr);
    expect(request.label, 'Example laptop');
    await vault.updateDevices(owner, 'demo', approve: request);
    expect((await vault.deviceList()).members, hasLength(2));
    await expectLater(
      vault.updateDevices(owner, 'demo', enabled: false),
      throwsA(isA<VaultException>()),
    );
    await vault.updateDevices(
      await vault.deviceList(),
      'demo',
      remove: 'laptop',
    );
    await expectLater(vault.inspectRequest(qr), throwsA(isA<VaultException>()));
    expect(writes, 3);
    identity = 'laptop';
    expect((await vault.deviceList()).trusted, isFalse);
    vault.lock();
    await expectLater(vault.deviceRequest(), throwsA(isA<VaultException>()));
  });

  test('重置后原来的待授权申请失效，关闭后同步授权要求消失', () async {
    await vault.updateDevices(await vault.deviceList(), 'demo', enabled: true);
    identity = 'desktop';
    final request = await vault.deviceRequest();
    identity = 'replacement';
    await vault.updateDevices(await vault.deviceList(), 'demo', enabled: true);
    final list = await vault.deviceList();
    expect(list.members.keys, ['replacement']);
    await expectLater(
      vault.inspectRequest(request),
      throwsA(isA<VaultException>()),
    );
    await vault.updateDevices(list, 'demo', enabled: false);
    expect((await vault.deviceList()).enabled, isFalse);
  });
}
