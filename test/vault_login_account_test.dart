import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/plugins/ai_tools.dart';
import 'package:keyfolio/vault/vault.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final site = VaultPlatform(id: VaultPlatform.newId(), name: '示例网站');
  final provider = VaultPlatform(id: VaultPlatform.newId(), name: '示例身份平台');
  final login = VaultAccount(
    id: VaultAccount.newId(),
    platformId: provider.id,
    username: 'example-user',
    password: 'private-test-password',
    website: 'https://provider.example',
    otpauthUri: 'otpauth://totp/test?secret=TESTONLY',
  );
  final siteId = VaultAccount.newId();
  VaultAccount account(String? loginId, {String label = '个人'}) => VaultAccount(
    id: siteId,
    platformId: site.id,
    loginAccountId: loginId,
    label: label,
    username: 'site-user',
    website: 'https://site.example',
  );

  late VaultController vault;
  late Directory root;
  late Map<String, String> folder;
  late List<String> autoFillHosts;
  String? backup;
  Future<VaultController> device(String name) async {
    final channel = MethodChannel('vault/login-test/$name');
    final autoFill = MethodChannel('vault/login-test/$name/autofill');
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'dataDirectory':
          return '${root.path}/$name';
        case 'derivePasswordKey':
          return base64Encode(List.filled(32, 3));
        case 'folderRead':
          return folder;
        case 'folderWrite':
          folder.addAll((call.arguments['entries'] as Map).cast());
          return null;
        case 'backupExport':
          backup = call.arguments['payload'] as String;
          return true;
        case 'backupPick':
          return backup;
        default:
          throw MissingPluginException(call.method);
      }
    });
    messenger.setMockMethodCallHandler(autoFill, (call) async {
      if (call.method == 'publish') {
        autoFillHosts = [
          for (final row in call.arguments['identities']) row['host'] as String,
        ];
      }
      return null;
    });
    final controller = VaultController(
      channel: channel,
      autoFillChannel: autoFill,
    );
    addTearDown(() {
      controller.dispose();
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(autoFill, null);
    });
    await controller.initialize();
    return controller;
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('login-account-test-');
    addTearDown(() => root.delete(recursive: true));
    folder = {};
    backup = null;
    vault = await device('local');
    await vault.setup('test');
    await vault.savePlatform(site);
    await vault.savePlatform(provider);
    await vault.saveAccount(login);
  });

  VaultAccount saved() => vault.accounts.singleWhere((a) => a.id == siteId);
  Matcher rejected(String message) => throwsA(
    isA<VaultException>().having((e) => e.message, '提示', contains(message)),
  );

  test('只保存关联 ID，重命名、加密草稿和备份恢复均保留关联，不跨站填充', () async {
    await vault.saveAccount(account(login.id));
    await vault.savePlatform(VaultPlatform(id: site.id, name: '新名称'));
    expect(saved().platform, '新名称');
    expect(saved().password, isEmpty);
    expect(saved().otpauthUri, isNull);
    expect(autoFillHosts, [login.website]);
    final draft = await vault.sealEditorDraft((
      account: account(login.id, label: '修改中'),
      baseline: saved(),
      form: {},
    ));
    expect(draft, isNot(contains(login.id)));
    expect(await vault.exportBackupFile(), isTrue);
    expect(backup, isNot(contains(login.id)));
    final disk = await File(
      '${vault.localDirectory.path}/vault-v1.json',
    ).readAsString();
    expect(disk, isNot(contains('loginAccountId')));
    vault.lock();
    await vault.unlock('test');
    expect(saved().loginAccountId, login.id);
    final restored = await vault.openEditorDraft(draft);
    expect(restored.account.loginAccountId, login.id);
    expect(restored.baseline!.loginAccountId, login.id);
    await vault.saveAccount(account(null));
    expect(saved().loginAccountId, isNull);
    final picked = (await vault.pickBackupFile())!;
    await vault.restoreBackup(picked, accountId: siteId);
    expect(saved().loginAccountId, login.id);
    expect(autoFillHosts, [login.website]);
  });

  test('排除自身、同平台、直接和间接循环、已存在的循环，保留其他合法链', () {
    VaultAccount row(String id, String platform, [String? link]) =>
        VaultAccount(id: id, platformId: platform, loginAccountId: link);
    final candidates = loginAccountCandidates(
      accountId: 'self',
      platformId: 'site',
      accounts: [
        row('self', 'site'),
        row('same', 'site'),
        row('indirect', 'second', 'direct'),
        row('direct', 'first', 'self'),
        row('cycle1', 'first', 'cycle2'),
        row('cycle2', 'second', 'cycle1'),
        row('other', 'first', 'valid'),
        row('valid', 'second'),
      ],
    );
    expect(candidates.map((a) => a.id), ['other', 'valid']);
  });

  test('拒绝无效关联、循环、同平台迁移和删除登录来源，解除后可删除', () async {
    await expectLater(vault.saveAccount(account(siteId)), rejected('自身'));
    await expectLater(
      vault.saveAccount(account(VaultAccount.newId())),
      rejected('找不到'),
    );
    final same = VaultAccount(id: VaultAccount.newId(), platformId: site.id);
    await vault.saveAccount(same);
    await expectLater(vault.saveAccount(account(same.id)), rejected('其他平台'));
    await vault.saveAccount(account(login.id));
    final third = VaultPlatform(id: VaultPlatform.newId(), name: '另一平台');
    await vault.savePlatform(third);
    final child = VaultAccount(
      id: VaultAccount.newId(),
      platformId: third.id,
      loginAccountId: siteId,
    );
    await vault.saveAccount(child);
    await expectLater(
      vault.saveAccount(
        VaultAccount(
          id: login.id,
          platformId: provider.id,
          loginAccountId: child.id,
        ),
      ),
      rejected('循环'),
    );
    await expectLater(
      vault.saveAccount(VaultAccount(id: login.id, platformId: site.id)),
      rejected('解除'),
    );
    await expectLater(vault.deleteAccount(login.id), rejected('解除'));
    expect(saved().loginAccountId, login.id);
    await vault.saveAccount(account(null));
    await vault.deleteAccount(login.id);
    expect(saved().loginAccountId, isNull);
    expect(vault.accounts.map((a) => a.id), contains(child.id));
  });

  test('同步期间另一端删除来源，保留失效关联并允许编辑、改绑或解除', () async {
    await vault.syncFolder();
    final peer = await device('peer');
    await peer.bootstrapFromFolder();
    await peer.unlock('test');
    await peer.deleteAccount(login.id);
    await vault.saveAccount(account(login.id));
    await peer.syncFolder();
    await vault.syncFolder();
    expect(vault.accounts.single.loginAccountId, login.id);
    await vault.saveAccount(account(login.id, label: '更新后'), baseline: saved());
    expect(saved().label, '更新后');
    expect(saved().loginAccountId, login.id);
    final replacement = VaultAccount(
      id: VaultAccount.newId(),
      platformId: provider.id,
    );
    await vault.saveAccount(replacement);
    await vault.saveAccount(account(replacement.id));
    expect(saved().loginAccountId, replacement.id);
    await peer.syncFolder();
    expect(peer.accounts.single.loginAccountId, login.id);
    await peer.saveAccount(account(null));
    expect(peer.accounts.single.loginAccountId, isNull);
    await expectLater(peer.saveAccount(account(login.id)), rejected('找不到'));
  });

  test('AI 修改账户或资产不泄露或丢失关联，过期编辑的冲突副本保留原关联', () async {
    await vault.saveAccount(account(login.id));
    final tools = AiVaultTools(
      vault,
      active: () => true,
      confirm: (_) async => true,
    );
    final rename = await tools.run('save_account', {
      'account_id': siteId,
      'label': '改名',
    });
    final add = await tools.run('save_asset', {
      'account_id': siteId,
      'name': '会员',
    });
    for (final result in [rename, add]) {
      expect(result.changed, isTrue);
      expect(jsonEncode(result.data), isNot(contains(login.id)));
    }
    expect(saved().loginAccountId, login.id);
    expect(saved().assets.single.name, '会员');
    final move = await tools.run('save_account', {
      'account_id': siteId,
      'platform_id': provider.id,
    });
    expect(move.changed, isFalse);
    expect(move.data['message'], contains('解除关联'));
    expect(jsonEncode(move.data), isNot(contains(login.id)));
    expect(saved().platformId, site.id);
    final baseline = saved();
    await vault.saveAccount(account(null));
    VaultAccount? copy;
    await vault.saveAccount(
      account(login.id, label: '另一编辑'),
      baseline: baseline,
      onConflictCopy: (a) => copy = a,
    );
    expect(saved().loginAccountId, isNull);
    expect(copy!.loginAccountId, login.id);
    await expectLater(vault.deleteAccount(login.id), rejected('解除'));
  });
}
