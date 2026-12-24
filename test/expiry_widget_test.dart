import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/accounts/expiry_widget.dart';
import 'package:keyfolio/vault/vault.dart';

class _Library extends VaultController {
  @override
  bool initialized = false;
  @override
  bool unlocked = false;
  @override
  bool hasVault = true;
  @override
  bool pendingImport = false;
  @override
  String? navigationVaultId = 'first';
  @override
  List<VaultAccount> accounts = [];
  void changed() => notifyListeners();
}

class _Channel extends MethodChannel {
  _Channel() : super('widget-test');
  final List<MethodCall> calls = [];
  Future<void> Function()? beforeAcknowledgement;
  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    calls.add(MethodCall(method, arguments));
    await beforeAcknowledgement?.call();
    return null;
  }
}

void main() {
  test('仅发布到期元数据，全天与精确时间分别处理，条目顺序不影响快照', () {
    final timed = DateTime.utc(2032, 2, 29, 23, 45, 30, 902);
    final account = VaultAccount(
      id: 'id-not-shared',
      platform: '服务商',
      username: 'secret-login',
      password: 'secret-password',
      otpauthUri: 'otpauth://secret',
      website: 'private.url',
      notes: 'private note',
      expiresAt: DateTime(2032, 2, 29),
      assets: [
        VaultAsset(
          id: 'secret-asset-id',
          name: '域名',
          type: 'private type',
          identifier: 'serial',
          notes: 'private asset note',
          expiresAt: timed,
          expiryDateOnly: false,
        ),
        const VaultAsset(id: 'hidden', name: '无日期'),
      ],
    );
    final other = VaultAccount(
      id: 'z',
      label: '  工作  ',
      expiresAt: DateTime(2040),
    );
    final summary = expiryWidgetSnapshot([
      other,
      account,
      const VaultAccount(id: 'none'),
    ]);
    expect(summary, {
      'version': 1,
      'items': [
        {
          'kind': 'account',
          'title': '账户',
          'platform': '服务商',
          'day': '2032-02-29',
        },
        {
          'kind': 'asset',
          'title': '域名',
          'platform': '服务商',
          'at': timed.millisecondsSinceEpoch,
        },
        {'kind': 'account', 'title': '工作', 'platform': '', 'day': '2040-01-01'},
      ],
    });
    expect(expiryWidgetSnapshot([account, other]), summary);
  });

  test('冷启动已锁库保留摘要，新解锁首刷；无变更、锁屏、空机和换库正确处理', () async {
    final vault = _Library();
    final bridge = _Channel();
    final publisher = ExpiryWidgetPublisher(vault, channel: bridge);
    addTearDown(publisher.dispose);
    Future<void> tick() => Future<void>.delayed(Duration.zero);
    vault.initialized = true;
    vault.changed();
    expect(bridge.calls, isEmpty);
    vault.unlocked = true;
    vault.changed();
    await tick();
    expect(bridge.calls.single.arguments, {'version': 1, 'items': []});
    vault.changed();
    vault.unlocked = false;
    vault.changed();
    await tick();
    expect(bridge.calls.length, 1);
    vault.navigationVaultId = 'replacement';
    vault.unlocked = true;
    vault.changed();
    await tick();
    expect(bridge.calls.map((c) => c.method), ['publish', 'clear', 'publish']);
    vault.pendingImport = true;
    vault.changed();
    await tick();
    vault.pendingImport = false;
    vault.hasVault = false;
    vault.unlocked = false;
    vault.changed();
    await tick();
    expect(bridge.calls.map((c) => c.method), [
      'publish',
      'clear',
      'publish',
      'clear',
    ]);
  });

  test('锁屏不清空提醒，回到前台只核验一次，锁库时等到解锁再补发', () async {
    final vault = _Library()
      ..initialized = true
      ..unlocked = true
      ..accounts = [
        VaultAccount(id: 'a', label: '续费', expiresAt: DateTime(2031, 5, 3)),
      ];
    final bridge = _Channel();
    final publisher = ExpiryWidgetPublisher(vault, channel: bridge);
    addTearDown(publisher.dispose);
    Future<void> tick() => Future<void>.delayed(Duration.zero);
    await tick();
    final original = bridge.calls.single.arguments;
    vault.unlocked = false;
    vault.accounts = [];
    vault.changed();
    publisher.resume();
    await tick();
    expect(bridge.calls, hasLength(1));
    vault.unlocked = true;
    vault.accounts = [
      VaultAccount(id: 'a', label: '续费', expiresAt: DateTime(2031, 5, 3)),
    ];
    vault.changed();
    await tick();
    expect(bridge.calls, hasLength(2));
    publisher.resume();
    await tick();
    vault.changed();
    await tick();
    expect(bridge.calls, hasLength(3));
    for (final call in bridge.calls) {
      expect(call.method, 'publish');
      expect(call.arguments, original);
    }
  });

  test('慢写入之后只发布最新摘要；出错可重试，换库不被旧数据覆盖', () async {
    final gate = Completer<void>();
    final vault = _Library()
      ..initialized = true
      ..unlocked = true;
    final bridge = _Channel()..beforeAcknowledgement = (() => gate.future);
    final publisher = ExpiryWidgetPublisher(vault, channel: bridge);
    addTearDown(publisher.dispose);
    VaultAccount item(String label) =>
        VaultAccount(id: 'id', label: label, expiresAt: DateTime(2040));
    void update(String title) {
      vault.accounts = [item(title)];
      vault.changed();
    }

    update('过渡状态');
    vault.pendingImport = true;
    vault.changed();
    vault.pendingImport = false;
    vault.navigationVaultId = 'second';
    update('最终状态');
    expect(bridge.calls.length, 1);
    bridge.beforeAcknowledgement = null;
    gate.complete();
    await Future<void>.delayed(Duration.zero);
    expect(bridge.calls.map((c) => c.method), ['publish', 'clear', 'publish']);
    expect(bridge.calls.last.arguments['items'][0]['title'], '最终状态');
    bridge.beforeAcknowledgement = () async {
      throw PlatformException(code: 'protected');
    };
    update('稍后发布');
    await Future<void>.delayed(Duration.zero);
    bridge.beforeAcknowledgement = null;
    publisher.refresh();
    await Future<void>.delayed(Duration.zero);
    expect(bridge.calls.map((c) => c.method), [
      'publish',
      'clear',
      'publish',
      'publish',
      'publish',
    ]);
  });
}
