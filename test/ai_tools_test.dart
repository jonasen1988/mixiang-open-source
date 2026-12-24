import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/plugins/ai_tools.dart';
import 'package:keyfolio/vault/vault.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late VaultController vault;
  late AiVaultTools tools;
  late List<String> prompts;
  const platform = VaultPlatform(
    id: '00000000-0000-4000-8000-000000000001',
    name: '域名服务',
  );
  const channel = MethodChannel('vault/ai-tools-test');
  const mockPassword = 'only-a-test-password';
  const mockOtp = 'otpauth://test-private-content';
  const mockNote = 'only-a-test-private-note';

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('ai-tools-test');
    addTearDown(() => dir.delete(recursive: true));
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'dataDirectory') return dir.path;
      if (call.method == 'derivePasswordKey') {
        return base64Encode(List.filled(32, 9));
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    vault = VaultController(channel: channel);
    addTearDown(vault.dispose);
    await vault.initialize();
    await vault.setup('test');
    await vault.savePlatform(platform);
    prompts = [];
    tools = AiVaultTools(
      vault,
      active: () => true,
      confirm: (summary) async {
        prompts.add(summary);
        return true;
      },
    );
  });

  VaultAccount account(String id, List<VaultAsset> assets) => VaultAccount(
    id: id,
    platformId: platform.id,
    platform: platform.name,
    label: '工作',
    username: '$id@example.invalid',
    password: mockPassword,
    otpauthUri: mockOtp,
    notes: mockNote,
    assets: assets,
  );

  test('批量设置提醒和续费只确认一次，同时更新两个账户并保留机密及关联', () async {
    const ids = [
      '00000000-0000-4000-8000-000000000002',
      '00000000-0000-4000-8000-000000000003',
    ];
    for (final id in ids) {
      await vault.saveAccount(
        account(id, [
          VaultAsset(
            id: 'shared',
            name: '域名',
            expiresAt: DateTime(2099, 1, 31),
            memoId: 'memo',
            notes: mockNote,
          ),
        ]),
      );
    }
    final result = await tools.run('batch_asset_schedule', {
      'items': [
        for (final id in ids) {'account_id': id, 'asset_id': 'shared'},
      ],
      'renew_months': 1,
      'advance_days': 7,
    });
    expect(result.changed, isTrue, reason: result.data.toString());
    expect(prompts, hasLength(1));
    expect(result.data['count'], 2);
    for (final a in vault.accounts) {
      expect(a.password, mockPassword);
      expect(a.assets.single.expiresAt, DateTime(2099, 2, 28));
      expect(a.assets.single.advanceReminder.days, 7);
      expect(a.assets.single.memoId, 'memo');
      expect(a.assets.single.notes, mockNote);
    }
    for (final value in [mockNote, mockPassword, mockOtp]) {
      expect(jsonEncode([result.data, prompts]), isNot(contains(value)));
    }
  });
  test('重复、取消及确认期间资产已改，整批不写入', () async {
    const id = '00000000-0000-4000-8000-000000000002';
    const other = '00000000-0000-4000-8000-000000000003';
    final old = VaultAsset(id: 'a', name: '账户资产', expiresAt: DateTime(2099));
    for (final key in [id, other]) {
      await vault.saveAccount(account(key, [old]));
    }
    final item = {'account_id': id, 'asset_id': 'a'};
    final batch = {
      'items': [
        item,
        {'account_id': other, 'asset_id': 'a'},
      ],
      'advance_days': 1,
    };
    final invalid = await tools.run('batch_asset_schedule', {
      ...batch,
      'items': [item, item],
    });
    expect(invalid.changed, isFalse);
    expect(prompts, isEmpty);
    for (final accept in [false, true]) {
      final reviewed = AiVaultTools(
        vault,
        active: () => true,
        confirm: (_) async {
          if (accept) {
            await vault.saveAccount(
              account(other, [old.withExpiry(DateTime(2100))]),
            );
          }
          return accept;
        },
      );
      final result = await reviewed.run('batch_asset_schedule', batch);
      expect(result.data['status'], accept ? 'error' : 'cancelled');
      expect(
        vault.accounts.every((a) => a.assets.single.advanceReminder.days == 0),
        isTrue,
      );
    }
  });

  test('按日期选择第二条同名资产，准确修改所属账户、保留机密及其他资产', () async {
    final first = VaultAsset(
      id: 'same',
      name: '域名',
      expiresAt: DateTime(2032, 2, 1),
    );
    final second = VaultAsset(
      id: 'same',
      name: '域名',
      expiresAt: DateTime(2032, 2, 29, 21),
      expiryDateOnly: false,
      notes: mockNote,
      type: '旧分类',
    );
    await vault.saveAccount(
      account('00000000-0000-4000-8000-000000000002', [first]),
    );
    await vault.saveAccount(
      account('00000000-0000-4000-8000-000000000003', [
        second,
        VaultAsset(id: 'later', name: '域名', expiresAt: DateTime(2032, 3, 1)),
      ]),
    );
    final found = await tools.run('list_expiries', {
      'kind': 'asset',
      'from_date': '2032-02-01',
      'through_date': '2032-02-29',
    });
    expect(found.data['total'], 2);
    expect(prompts, isEmpty);
    final selected = found.targets[1];
    expect(selected.accountId, '00000000-0000-4000-8000-000000000003');
    expect(found.targets[0].id, selected.id);
    final saved = await tools.run('save_asset', {
      'account_id': selected.accountId,
      'asset_id': selected.id,
      'advance_days': 7,
    });
    expect(saved.changed, isTrue);
    expect(saved.data['item']['advance_days'], 7);
    expect(prompts.single, contains('提前 7 天'));
    final a = vault.accounts.firstWhere(
      (a) => a.id == '00000000-0000-4000-8000-000000000003',
    );
    expect(a.password, mockPassword);
    expect(a.otpauthUri, mockOtp);
    expect(a.notes, mockNote);
    expect(a.assets.first.notes, mockNote);
    expect(a.assets.first.type, '旧分类');
    expect(a.assets.last.advanceReminder, AssetAdvanceReminder.none);
    expect(
      vault.accounts
          .firstWhere((a) => a.id == '00000000-0000-4000-8000-000000000002')
          .assets
          .single
          .advanceReminder,
      AssetAdvanceReminder.none,
    );
    final open = await tools.run('open_record', {
      'kind': 'asset',
      'id': selected.id,
      'account_id': selected.accountId,
    });
    expect(
      open.targets.single.accountId,
      '00000000-0000-4000-8000-000000000003',
    );
    for (final result in [found, saved, open]) {
      final json = jsonEncode(result.data);
      for (final secret in [
        mockPassword,
        mockOtp,
        mockNote,
        '@example.invalid',
      ]) {
        expect(json, isNot(contains(secret)));
      }
    }
  });

  test('生成密码只进入本地加密账密；工具不可接收明文密码', () async {
    final create = await tools.run('save_account', {
      'platform_id': platform.id,
      'username': 'name',
      'generate_password': true,
    });
    expect(create.changed, isTrue);
    final a = vault.accounts.single;
    expect(a.password.length, 24);
    expect(jsonEncode(create.data), isNot(contains(a.password)));
    expect(prompts.single, isNot(contains(a.password)));
    final denied = await tools.run('save_account', {
      'account_id': a.id,
      'password': mockPassword,
    });
    expect(denied.data['status'], 'error');
    expect(vault.accounts.single.password, a.password);
    final rotate = await tools.run('save_account', {
      'account_id': a.id,
      'generate_password': true,
    });
    expect(rotate.changed, isTrue);
    expect(vault.accounts.single.password, isNot(a.password));
    expect(prompts.last, contains('替换'));
  });

  test('取消、锁定、重新解锁均不允许迟到的写入；自建确认不依赖模型', () async {
    final dismissed = AiVaultTools(
      vault,
      active: () => true,
      confirm: (_) async => false,
    );
    final denied = await dismissed.run('create_platform', {'name': '取消'});
    expect(denied.data['status'], 'cancelled');
    final pending = Completer<bool>();
    final waiting = AiVaultTools(
      vault,
      active: () => true,
      confirm: (_) => pending.future,
    );
    final creating = waiting.run('create_platform', {'name': '迟到'});
    vault.lock();
    await vault.unlock('test');
    pending.complete(true);
    expect((await creating).data['status'], 'error');
    expect((await waiting.run('list_expiries', {})).data['status'], 'error');
    expect(vault.platforms.map((p) => p.name), [platform.name]);
  });

  test('确认期间其他设备更新同一账户，返回新冲突副本并保持原账户', () async {
    final initial = account('00000000-0000-4000-8000-000000000004', [
      VaultAsset(id: 'asset', name: '域名', expiresAt: DateTime(2032, 1, 1)),
    ]);
    await vault.saveAccount(initial);
    final concurrent = AiVaultTools(
      vault,
      active: () => true,
      confirm: (_) async {
        await vault.saveAccount(
          VaultAccount(
            id: initial.id,
            platformId: initial.platformId,
            label: '远端改名',
            assets: initial.assets,
            password: mockPassword,
          ),
          baseline: initial,
        );
        return true;
      },
    );
    final saved = await concurrent.run('save_asset', {
      'account_id': '00000000-0000-4000-8000-000000000004',
      'asset_id': 'asset',
      'advance_days': 1,
    });
    expect(saved.data['status'], 'conflict_copy');
    expect(
      saved.targets.single.accountId,
      isNot('00000000-0000-4000-8000-000000000004'),
    );
    expect(
      vault.accounts
          .firstWhere((a) => a.id == '00000000-0000-4000-8000-000000000004')
          .assets
          .single
          .advanceReminder,
      AssetAdvanceReminder.none,
    );
  });

  test('创建平台与资产，追加备忘录保留清单，标题搜索与结果不发送原正文', () async {
    final p = await tools.run('create_platform', {'name': '我的平台'});
    final acc = await tools.run('save_account', {
      'platform_id': p.targets.single.id,
      'label': '个人',
    });
    final asset = await tools.run('save_asset', {
      'account_id': acc.targets.single.id,
      'name': '会员',
      'expires': '2032-02-29',
      'advance_days': 7,
    });
    expect(asset.data['item']['advance_days'], 7);
    final note = await tools.run('save_note', {
      'title': '续费记录',
      'body': mockNote,
    });
    final record = vault.notes.single;
    await vault.saveNote(
      record.copyWith(
        checklist: [
          const VaultChecklistItem(id: 'line', text: '保留', checked: true),
        ],
      ),
      baseline: record,
    );
    final addition = await tools.run('save_note', {
      'note_id': note.targets.single.id,
      'append': '提醒已设置',
    });
    final found = await tools.run('search_records', {
      'kind': 'note',
      'query': '续费',
    });
    expect(vault.notes.single.body, '$mockNote\n提醒已设置');
    expect(vault.notes.single.checklist.single.checked, isTrue);
    expect(found.targets.single.id, note.targets.single.id);
    for (final r in [note, addition, found]) {
      expect(jsonEncode(r.data), isNot(contains(mockNote)));
    }
  });

  test('AI 不可查询或修改独立上锁的备忘录，即使本机开启搜索', () async {
    final now = DateTime.now();
    final record = await vault.saveNote(
      VaultNote(
        id: VaultNote.newId(),
        createdAt: now,
        updatedAt: now,
        title: '私人清单',
        body: mockNote,
      ),
    );
    await vault.setNotePassword(record.id, 'note-secret');
    await vault.setIncludeLockedNotesInSearch(true, 'test');
    final result = await tools.run('search_records', {
      'kind': 'note',
      'query': '私人',
    });
    expect(result.targets, isEmpty);
    expect(jsonEncode(result.data), isNot(contains('私人清单')));
    await tools.run('save_note', {'note_id': record.id, 'append': '修改'});
    expect(prompts, isEmpty);
    expect(vault.notes.single.body, mockNote);
  });

  test('无效时间、无到期日提醒、超范围提醒和不明工具不能修改记录', () async {
    await vault.saveAccount(
      account('00000000-0000-4000-8000-000000000005', []),
    );
    for (final args in [
      {'expires': '2031-02-29'},
      {'expires': '2032-01-01 25:00'},
      {'advance_days': 1},
      {'advance_days': 5, 'expires': '2032-01-02'},
      {'asset_id': 'missing'},
    ]) {
      final result = await tools.run('save_asset', {
        'account_id': '00000000-0000-4000-8000-000000000005',
        'name': '测试',
        ...args,
      });
      expect(result.data['status'], 'error');
    }
    expect((await tools.run('delete_all', {})).data['status'], 'error');
    expect(vault.accounts.single.assets, isEmpty);
    expect(prompts, isEmpty);
  });
}
