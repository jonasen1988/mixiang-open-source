import '../accounts/asset_renewal.dart';
import '../ui/pinyin_search.dart';
import '../ui/l10n.dart';
import 'dart:math';

import '../accounts/reminders.dart';
import '../vault/vault.dart';

class AiRecordTarget {
  const AiRecordTarget(this.kind, this.id, this.label, {this.accountId});

  final String kind, id, label;
  final String? accountId;
}

class AiToolResult {
  const AiToolResult(
    this.data, {
    this.targets = const [],
    this.changed = false,
  });

  final Map<String, dynamic> data;
  final List<AiRecordTarget> targets;
  final bool changed;
}

typedef _Json = Map<String, dynamic>;
typedef _Expiry = ({DateTime? date, bool dayOnly});

_Json _text(String description, {List<String>? choices}) => {
  'type': 'string',
  'description': description,
  'enum': ?choices,
};

_Json _tool(
  String name,
  String description,
  _Json properties, [
  List<String> required = const [],
]) => {
  'type': 'function',
  'function': {
    'name': name,
    'description': description,
    'parameters': {
      'type': 'object',
      'properties': properties,
      'required': required,
      'additionalProperties': false,
    },
  },
};

/// The only data sent back to the model is the explicit projection in [data].
class _Record {
  const _Record(
    this.target,
    this.data, {
    this.searchTerms = const [],
    this.due,
  });
  final AiRecordTarget target;
  final _Json data;
  final List<String> searchTerms;
  final DateTime? due;
}

class AiVaultTools {
  AiVaultTools(this.vault, {required this.active, required this.confirm})
    : _session = vault.sessionGeneration,
      _vaultId = vault.navigationVaultId;

  final VaultController vault;
  final bool Function() active;
  final Future<bool> Function(String summary) confirm;
  final int _session;
  final String? _vaultId;

  static final _id = _text('使用工具结果中的稳定 ID。');
  static final _expiryField = _text(
    '本地日期 YYYY-MM-DD 或 YYYY-MM-DD HH:mm。省略保留原值；空字符串明确移除到期日。',
  );
  static const _offsetField = {'type': 'integer', 'minimum': 0};
  static const _pageSize = 20;
  static final schemas = <_Json>[
    _tool(
      'search_records',
      '搜索平台、账户、账户资产或备忘录标题。可本地匹配账户登录名和网站。使用结果顺序回答追问；同名时让用户选择。',
      {
        'kind': _text(
          '查询类型',
          choices: ['all', 'platform', 'account', 'asset', 'note'],
        ),
        'query': _text('名称关键词，可留空。'),
        'platform_id': _id,
        'account_id': _id,
        'offset': _offsetField,
      },
    ),
    _tool('list_expiries', '按本地到期日期排序列出账户和资产。日期范围包含首尾两天。', {
      'from_date': _text('本地起始日期 YYYY-MM-DD。'),
      'through_date': _text('本地结束日期 YYYY-MM-DD。'),
      'kind': _text('到期项目类型', choices: ['all', 'account', 'asset']),
      'offset': _offsetField,
    }),
    _tool(
      'create_platform',
      '创建平台。返回可用于新建账户的平台 ID。',
      {'name': _text('平台名称')},
      ['name'],
    ),
    _tool(
      'save_account',
      '新建时提供 platform_id 和 label 或 username；编辑时用 account_id，只传明确要改的字段。密码只可在本机生成并保存。',
      {
        'account_id': _id,
        'platform_id': _id,
        'label': _text('账户别名'),
        'username': _text('登录用户名或邮箱'),
        'website': _text('网站地址'),
        'expires': _expiryField,
        'generate_password': {
          'type': 'boolean',
          'description': '用户明确要求生成并存储随机密码时才设为 true。不会修改网站端的密码。',
        },
      },
    ),
    _tool(
      'batch_asset_schedule',
      tr(
        '批量续费登记或调整资产到期提醒。先查询，再按每组账户和资产 ID 指定，限 30 项。有到期日的资产才能续费。只改本机记录，不会付款。',
        'Record renewals or change reminders for up to 30 assets. Look up each account/asset ID pair first. Renewals require an expiry. Local records only, no payments.',
      ),
      {
        'items': {
          'type': 'array',
          'minItems': 1,
          'maxItems': 30,
          'items': {
            'type': 'object',
            'additionalProperties': false,
            'properties': {'account_id': _id, 'asset_id': _id},
            'required': <String>['account_id', 'asset_id'],
          },
        },
        'renew_months': {
          'type': 'integer',
          'enum': [1, 3, 6, 12],
        },
        'advance_days': {
          'type': 'integer',
          'enum': [0, 1, 7],
        },
      },
      ['items'],
    ),
    _tool(
      'save_asset',
      '在指定账户新建资产（需要 name）或按 account_id 和 asset_id 成对修改资产。提前提醒只对有到期日的资产有效。',
      {
        'account_id': _id,
        'asset_id': _id,
        'name': _text('资产名称'),
        'expires': _expiryField,
        'advance_days': {
          'type': 'integer',
          'enum': [0, 1, 7],
        },
      },
      ['account_id'],
    ),
    _tool(
      'save_note',
      '保存备忘录。新建传标题或正文。编辑必须提供 note_id；优先使用 append 追加，用 body 才会替换整个正文。',
      {
        'note_id': _id,
        'title': _text('标题'),
        'body': _text('新正文，编辑时将替换原正文。'),
        'append': _text('追加到原正文末尾的文字。'),
      },
    ),
    _tool(
      'open_record',
      '展示一个可直接打开记录的本机按钮。使用前面查到的 ID，资产另需所属 account_id。',
      {
        'kind': _text(
          '记录类型',
          choices: ['platform', 'account', 'asset', 'note'],
        ),
        'id': _id,
        'account_id': _id,
      },
      ['kind', 'id'],
    ),
  ];

  void _checkSession() {
    if (!active() ||
        !vault.unlocked ||
        vault.sessionGeneration != _session ||
        vault.navigationVaultId != _vaultId ||
        _vaultId == null) {
      throw const VaultException('本次助手会话已结束，请解锁后重新打开。');
    }
  }

  Future<AiToolResult> run(String name, Map<String, dynamic> arguments) async {
    try {
      _checkSession();
      final spec = schemas
          .map((e) => e['function'] as _Json)
          .where((e) => e['name'] == name)
          .firstOrNull;
      if (spec == null) throw const FormatException('此操作不可用。');
      _validate(arguments, spec['parameters'] as _Json);
      switch (name) {
        case 'search_records':
          return _search(arguments);
        case 'list_expiries':
          return _expiries(arguments);
        case 'open_record':
          return _open(arguments);
        case 'create_platform':
          return await _createPlatform(arguments);
        case 'save_account':
          return await _saveAccount(arguments);
        case 'batch_asset_schedule':
          return await _schedule(arguments);
        case 'save_asset':
          return await _saveAsset(arguments);
        case 'save_note':
          return await _saveNote(arguments);
        default:
          throw const FormatException('此操作不可用。');
      }
    } on FormatException catch (error) {
      return AiToolResult({'status': 'error', 'message': error.message});
    } on VaultException catch (error) {
      // Vault or platform exceptions may refer to a private record or filesystem path.
      return AiToolResult({
        'status': 'error',
        'message': error.code == 'login_account_in_use'
            ? '此操作会使登录关联失效，请先在账户编辑页更换或解除关联。'
            : '操作未能确认完成，请检查保险箱解锁状态并重新查询当前记录。',
      });
    } on _Cancelled {
      return const AiToolResult({
        'status': 'cancelled',
        'message': '用户取消了这项修改。',
      });
    }
  }

  void _validate(_Json args, _Json schema) {
    final fields = schema['properties'] as _Json;
    for (final key in schema['required'] as List<String>) {
      if (!args.containsKey(key)) throw FormatException('缺少参数 $key。');
    }
    for (final entry in args.entries) {
      final rule = fields[entry.key] as _Json?;
      if (rule == null) throw const FormatException('请求包含未支持的字段。');
      final v = entry.value;
      final valid = switch (rule['type']) {
        'string' =>
          v is String &&
              v.length <=
                  (['append', 'body'].contains(entry.key) ? 32000 : 1024),
        'integer' => v is int && v >= 0,
        'boolean' => v is bool,
        'array' =>
          v is List &&
              v.isNotEmpty &&
              v.length <= 30 &&
              v.every((e) => e is _Json),
        _ => false,
      };
      if (!valid ||
          (rule['enum'] is List && !(rule['enum'] as List).contains(v))) {
        throw FormatException('参数 ${entry.key} 的值无效。');
      }
    }
  }

  Future<void> _approve(String message) async {
    _checkSession();
    if (!await confirm(message)) throw const _Cancelled();
    _checkSession();
  }

  String _accountName(VaultAccount a) =>
      a.label.trim().isEmpty ? '未命名账户' : a.label;
  String _noteName(VaultNote n) => n.title.trim().isEmpty ? '无标题备忘录' : n.title;

  _Record _platformRecord(VaultPlatform p) => _Record(
    AiRecordTarget('platform', p.id, p.name),
    {'kind': 'platform', 'id': p.id, 'name': p.name},
    searchTerms: [p.name],
  );

  _Record _accountRecord(VaultAccount a, [VaultAsset? asset]) {
    final accountName = _accountName(a);
    final target = asset == null
        ? AiRecordTarget('account', a.id, accountName)
        : AiRecordTarget('asset', asset.id, asset.name, accountId: a.id);
    final date = asset == null ? a.expiresAt : asset.expiresAt;
    final dayOnly = asset?.expiryDateOnly ?? a.expiryDateOnly;
    return _Record(
      target,
      {
        'kind': target.kind,
        'id': target.id,
        'name': target.label,
        'platform_id': a.platformId,
        'platform': a.platform,
        'account_id': a.id,
        'account': accountName,
        if (date != null) 'expires': displayExpiry(date, dateOnly: dayOnly),
        if (asset != null) 'advance_days': asset.advanceReminder.days,
      },
      due: date,
      searchTerms: [
        a.platform,
        a.label,
        a.username,
        a.website,
        if (asset != null) asset.name,
      ],
    );
  }

  _Record _noteRecord(VaultNote n) => _Record(
    AiRecordTarget('note', n.id, _noteName(n)),
    {'kind': 'note', 'id': n.id, 'name': _noteName(n)},
    searchTerms: [n.title],
  );

  Iterable<_Record> _records(String kind) sync* {
    if (kind == 'all' || kind == 'platform') {
      yield* vault.platforms.map(_platformRecord);
    }
    if (kind == 'all' || kind == 'account' || kind == 'asset') {
      for (final a in vault.accounts) {
        if (kind != 'asset') yield _accountRecord(a);
        if (kind != 'account') {
          for (final asset in a.assets) {
            yield _accountRecord(a, asset);
          }
        }
      }
    }
    if (kind == 'all' || kind == 'note') {
      yield* vault.notes
          .where((n) => n.deletedAt == null && !vault.isNoteProtected(n))
          .map(_noteRecord);
    }
  }

  AiToolResult _page(List<_Record> records, int offset) {
    final page = records.skip(offset).take(_pageSize).toList();
    return AiToolResult(
      {
        'status': 'ok',
        'offset': offset,
        'total': records.length,
        if (offset + page.length < records.length)
          'next_offset': offset + page.length,
        'items': [for (final r in page) r.data],
      },
      targets: [for (final r in page) r.target],
    );
  }

  AiToolResult _search(_Json args) {
    final needle = (args['query'] as String? ?? '').trim().toLowerCase();
    return _page(
      _records(args['kind'] ?? 'all').where((r) {
        if (args.containsKey('platform_id') &&
            args['platform_id'] !=
                (r.target.kind == 'platform'
                    ? r.target.id
                    : r.data['platform_id'])) {
          return false;
        }
        if (args.containsKey('account_id') &&
            args['account_id'] != r.data['account_id']) {
          return false;
        }
        return needle.isEmpty ||
            r.searchTerms.any((s) => matchesPinyin(s, needle));
      }).toList(),
      args['offset'] ?? 0,
    );
  }

  AiToolResult _expiries(_Json args) {
    final from = _filterDate(args['from_date']);
    final through = _filterDate(args['through_date']);
    if (from != null && through != null && through.isBefore(from)) {
      throw const FormatException('起始日期应早于或等于结束日期。');
    }
    final until = through == null
        ? null
        : DateTime(through.year, through.month, through.day + 1);
    final rows =
        _records(args['kind'] ?? 'all').where((r) {
          final due = r.due;
          return due != null &&
              (from == null || !due.isBefore(from)) &&
              (until == null || due.isBefore(until));
        }).toList()..sort((a, b) {
          final byDate = a.due!.compareTo(b.due!);
          if (byDate != 0) return byDate;
          final byAccount = (a.data['account_id'] as String).compareTo(
            b.data['account_id'] as String,
          );
          if (byAccount != 0) return byAccount;
          return a.target.id.compareTo(b.target.id);
        });
    return _page(rows, args['offset'] ?? 0);
  }

  AiToolResult _open(_Json args) {
    if (args['kind'] == 'asset' && !args.containsKey('account_id')) {
      throw const FormatException('打开资产需要所属账户 ID。');
    }
    final row = _records(args['kind'])
        .where(
          (r) =>
              r.target.id == args['id'] &&
              (r.target.kind != 'asset' ||
                  r.target.accountId == args['account_id']),
        )
        .firstOrNull;
    if (row == null) throw const FormatException('此记录已移除，请重新查询。');
    return AiToolResult(
      {'status': 'ok', 'item': row.data},
      targets: [row.target],
    );
  }

  AiToolResult _saved(_Record record, {bool conflict = false}) => AiToolResult(
    {
      'status': conflict ? 'conflict_copy' : 'saved',
      'item': record.data,
      if (conflict) 'message': '保存期间原记录已改变，已保存独立冲突副本。',
    },
    targets: [record.target],
    changed: true,
  );

  VaultPlatform _platform(String id) =>
      vault.platforms.where((p) => p.id == id).firstOrNull ??
      (throw const FormatException('找不到所属平台，请先查询或创建平台。'));
  VaultAccount _account(String id) =>
      vault.accounts.where((a) => a.id == id).firstOrNull ??
      (throw const FormatException('找不到指定账户，请重新查询。'));
  VaultAsset _asset(VaultAccount account, String id) =>
      account.assets.where((a) => a.id == id).firstOrNull ??
      (throw const FormatException('找不到这个账户下的资产，请重新查询。'));
  VaultNote _note(String id) =>
      vault.notes
          .where(
            (n) =>
                n.id == id && n.deletedAt == null && !vault.isNoteProtected(n),
          )
          .firstOrNull ??
      (throw const FormatException('找不到可编辑的备忘录。'));

  Future<AiToolResult> _createPlatform(_Json args) async {
    final name = (args['name'] as String).trim();
    if (name.isEmpty) throw const FormatException('平台名称不能为空。');
    final existing = vault.platforms
        .where((p) => p.name.toLowerCase() == name.toLowerCase())
        .firstOrNull;
    if (existing != null) {
      final row = _platformRecord(existing);
      return AiToolResult(
        {'status': 'ok', 'message': '平台已经存在。', 'item': row.data},
        targets: [row.target],
      );
    }
    await _approve('创建平台「$name」');
    final platform = VaultPlatform(id: VaultPlatform.newId(), name: name);
    await vault.savePlatform(platform);
    _checkSession();
    return _saved(_platformRecord(_platform(platform.id)));
  }

  Future<({VaultAccount account, bool conflict})> _persistAccount(
    VaultAccount next,
    VaultAccount? original,
  ) async {
    String? copyId;
    await vault.saveAccount(
      next,
      baseline: original,
      onConflictCopy: (copy) => copyId = copy.id,
    );
    _checkSession();
    return (account: _account(copyId ?? next.id), conflict: copyId != null);
  }

  Future<AiToolResult> _saveAccount(_Json args) async {
    final accountId = args['account_id'] as String?;
    final old = accountId == null ? null : _account(accountId);
    final platform = _platform(
      args['platform_id'] as String? ?? old?.platformId ?? '',
    );
    final label = (args['label'] as String?)?.trim() ?? old?.label ?? '';
    final username =
        (args['username'] as String?)?.trim() ?? old?.username ?? '';
    if (label.isEmpty && username.isEmpty) {
      throw const FormatException('请填写账户别名或用户名。');
    }
    final expiry = _readExpiry(
      args,
      old?.expiresAt,
      old?.expiryDateOnly ?? true,
    );
    final generate = args['generate_password'] == true;
    final changes = <String>[
      if (args.containsKey('platform_id') && old != null)
        '所属平台：${platform.name}',
      if (args.containsKey('label')) '别名：$label',
      if (args.containsKey('username')) '用户名：$username',
      if (args.containsKey('website')) '网址：${args['website']}',
      if (args.containsKey('expires')) _expiryLine(expiry),
      if (generate)
        old?.password.isNotEmpty == true
            ? '用本机生成的新密码替换秘箱保存的旧密码（网站端需另行修改）'
            : '在本机生成并保存随机密码',
    ];
    if (changes.isEmpty) throw const FormatException('没有指定要修改的账户字段。');
    final identity = old == null
        ? platform.name
        : '${old.platform} · ${_accountName(old)}${old.username.isEmpty ? '' : '（${old.username}）'}';
    await _approve(
      '${old == null ? '新建账户' : '修改账户'} · $identity\n${changes.join('\n')}',
    );
    final next = VaultAccount(
      id: old?.id ?? VaultAccount.newId(),
      platformId: platform.id,
      platform: platform.name,
      loginAccountId: old?.loginAccountId,
      label: label,
      username: username,
      website: (args['website'] as String?)?.trim() ?? old?.website ?? '',
      password: generate ? _password() : old?.password ?? '',
      notes: old?.notes ?? '',
      otpauthUri: old?.otpauthUri,
      assets: old?.assets ?? const [],
      expiresAt: expiry.date,
      expiryDateOnly: expiry.dayOnly,
      expiryLabel: old?.expiryLabel ?? '账户',
    );
    final saved = await _persistAccount(next, old);
    return _saved(_accountRecord(saved.account), conflict: saved.conflict);
  }

  Future<AiToolResult> _schedule(_Json args) async {
    final months = args['renew_months'] as int?;
    final days = args['advance_days'] as int?;
    final changes = <VaultAccount, Map<String, VaultAsset>>{};
    final lines = <String>[];
    final targets = <AiRecordTarget>[];
    final now = DateTime.now();
    if (months == null && days == null) {
      throw FormatException(
        tr('请指定续费时长或提醒天数。', 'Specify a renewal period or reminder.'),
      );
    }
    for (final item in (args['items'] as List).cast<_Json>()) {
      if (item.length != 2 ||
          item['account_id'] is! String ||
          item['asset_id'] is! String) {
        throw FormatException(
          tr('需要账户和资产标识。', 'Account and asset IDs required.'),
        );
      }
      final account = _account(item['account_id']);
      final asset = _asset(account, item['asset_id']);
      if (asset.expiresAt == null ||
          (changes[account]?.containsKey(asset.id) ?? false)) {
        throw FormatException(
          tr(
            '资产重复或缺少到期日，未修改。',
            'Duplicate asset or missing expiry. No changes.',
          ),
        );
      }
      final date = months == null
          ? asset.expiresAt!
          : renewalDate(asset, months, now);
      final reminder = days == null
          ? asset.advanceReminder
          : AssetAdvanceReminder.values.firstWhere((r) => r.days == days);
      final next = VaultAsset(
        id: asset.id,
        name: asset.name,
        expiresAt: date,
        expiryDateOnly: asset.expiryDateOnly,
        advanceReminder: reminder,
      );
      (changes[account] ??= {})[asset.id] = next;
      final before = displayExpiry(
        asset.expiresAt!,
        dateOnly: asset.expiryDateOnly,
      );
      final after = displayExpiry(date, dateOnly: asset.expiryDateOnly);
      lines.add(
        [
          '${account.platform} · ${_accountName(account)} · ${asset.name}',
          if (months != null) '$before → $after',
          if (days != null)
            tr(
              '提前提醒 ${asset.advanceReminder.days} → $days 天（0 为关闭）',
              'Reminder ${asset.advanceReminder.days} → $days days (0 = off)',
            ),
        ].join('\n'),
      );
      targets.add(_accountRecord(account, asset).target);
    }
    final count = lines.length;
    await _approve(
      [
        tr(
          '批量更新 $count 项资产，仅登记，不付款',
          'Update $count assets. No payment will be made.',
        ),
        ...lines,
      ].join('\n\n'),
    );
    await vault.applyAssetSchedule(changes, active: active);
    return AiToolResult(
      {'status': 'saved', 'count': count},
      targets: targets,
      changed: true,
    );
  }

  Future<AiToolResult> _saveAsset(_Json args) async {
    final account = _account(args['account_id']);
    final id = args['asset_id'] as String?;
    final old = id == null ? null : _asset(account, id);
    final name = (args['name'] as String?)?.trim() ?? old?.name ?? '';
    if (name.isEmpty) throw const FormatException('资产名称不能为空。');
    final expiry = _readExpiry(
      args,
      old?.expiresAt,
      old?.expiryDateOnly ?? true,
    );
    final days =
        args['advance_days'] as int? ??
        (expiry.date == null ? 0 : old?.advanceReminder.days ?? 0);
    if (days != 0 && expiry.date == null) {
      throw const FormatException('设置提前提醒需要先设置到期日。');
    }
    final changes = <String>[
      if (args.containsKey('name')) '名称：$name',
      if (args.containsKey('expires')) _expiryLine(expiry),
      if (args.containsKey('advance_days'))
        '提醒：${days == 0 ? '不提前' : '提前 $days 天'}',
    ];
    if (changes.isEmpty) throw const FormatException('没有指定要修改的资产字段。');
    await _approve(
      '${old == null ? '新建资产' : '修改资产'} · ${account.platform} · ${_accountName(account)}${account.username.isEmpty ? '' : '（${account.username}）'} · ${old?.name ?? name}\n${changes.join('\n')}',
    );
    final asset = VaultAsset(
      id: old?.id ?? VaultAsset.newId(),
      memoId: old?.memoId,
      name: name,
      expiresAt: expiry.date,
      expiryDateOnly: expiry.dayOnly,
      advanceReminder: AssetAdvanceReminder.values.firstWhere(
        (r) => r.days == days,
      ),
      type: old?.type ?? '',
      identifier: old?.identifier ?? '',
      notes: old?.notes ?? '',
    );
    final updated = VaultAccount(
      id: account.id,
      platformId: account.platformId,
      platform: account.platform,
      loginAccountId: account.loginAccountId,
      label: account.label,
      username: account.username,
      password: account.password,
      website: account.website,
      notes: account.notes,
      otpauthUri: account.otpauthUri,
      expiresAt: account.expiresAt,
      expiryDateOnly: account.expiryDateOnly,
      expiryLabel: account.expiryLabel,
      assets: [
        for (final a in account.assets)
          if (a.id == asset.id) asset else a,
        if (old == null) asset,
      ],
    );
    final saved = await _persistAccount(updated, account);
    return _saved(
      _accountRecord(saved.account, _asset(saved.account, asset.id)),
      conflict: saved.conflict,
    );
  }

  Future<AiToolResult> _saveNote(_Json args) async {
    final id = args['note_id'] as String?;
    final old = id == null ? null : _note(id);
    final title = (args['title'] as String?)?.trim() ?? old?.title ?? '';
    if (args.containsKey('append') && args.containsKey('body')) {
      throw const FormatException('追加和替换正文不能同时使用。');
    }
    final append = args['append'] as String?;
    final body = append == null
        ? args['body'] as String? ?? old?.body ?? ''
        : [if (old?.body.isNotEmpty == true) old!.body, append].join('\n');
    if (!args.keys.any(['append', 'body', 'title'].contains)) {
      throw const FormatException('没有指定备忘录内容。');
    }
    if (old == null && title.isEmpty && body.trim().isEmpty) {
      throw const FormatException('备忘录内容不能为空。');
    }
    final preview = [
      if (args.containsKey('title')) '标题：$title',
      if (append != null) '追加正文：$append',
      if (args.containsKey('body'))
        '${old == null ? '正文' : '替换整个正文'}：${args['body']}',
    ];
    await _approve(
      '${old == null ? '新建备忘录' : '修改备忘录「${_noteName(old)}」'}\n${preview.join('\n')}',
    );
    if (id != null) _note(id);
    final now = DateTime.now();
    final note =
        (old ??
                VaultNote(
                  id: VaultNote.newId(),
                  createdAt: now,
                  updatedAt: now,
                ))
            .copyWith(title: title, body: body, updatedAt: now);
    final saved = await vault.saveNote(note, baseline: old);
    _checkSession();
    return _saved(_noteRecord(_note(saved.id)), conflict: saved.id != note.id);
  }

  DateTime? _filterDate(String? date) {
    if (date == null) return null;
    final parsed = _parseExpiry(date);
    if (!parsed.dayOnly || parsed.date == null) {
      throw const FormatException('查询日期格式为 YYYY-MM-DD。');
    }
    return parsed.date;
  }

  _Expiry _readExpiry(_Json args, DateTime? date, bool dayOnly) =>
      args.containsKey('expires')
      ? _parseExpiry(args['expires'] as String)
      : (date: date, dayOnly: dayOnly);

  _Expiry _parseExpiry(String raw) {
    if (raw.isEmpty) return (date: null, dayOnly: true);
    final m = RegExp(
      r'^(\d{4})-(\d{2})-(\d{2})(?:[ T](\d{2}):(\d{2}))?$',
    ).firstMatch(raw);
    if (m == null) throw const FormatException('日期格式无效。');
    final y = int.parse(m[1]!), month = int.parse(m[2]!), d = int.parse(m[3]!);
    final h = int.parse(m[4] ?? '0'), min = int.parse(m[5] ?? '0');
    final value = DateTime(y, month, d, h, min);
    if (value.year != y ||
        value.month != month ||
        value.day != d ||
        value.hour != h ||
        value.minute != min) {
      throw const FormatException('该本地日期或时刻不存在。');
    }
    return (date: value, dayOnly: m[4] == null);
  }

  String _expiryLine(_Expiry e) => e.date == null
      ? '移除到期日'
      : '到期：${displayExpiry(e.date!, dateOnly: e.dayOnly)}';

  String _password() {
    final random = Random.secure();
    const alphabets = [
      'ABCDEFGHJKLMNPQRSTUVWXYZ',
      'abcdefghijkmnopqrstuvwxyz',
      '23456789',
      '!@#%+-_=',
    ];
    final all = alphabets.join();
    final chars = [
      for (final group in alphabets) group[random.nextInt(group.length)],
    ];
    while (chars.length < 24) {
      chars.add(all[random.nextInt(all.length)]);
    }
    return (chars..shuffle(random)).join();
  }
}

class _Cancelled implements Exception {
  const _Cancelled();
}
