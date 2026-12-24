import 'dart:async';

import 'package:flutter/material.dart';

import '../ui/library.dart';
import '../ui/style.dart';
import '../vault/vault.dart';
import 'account_clipboard.dart';
import 'asset_memo.dart';
import 'asset_renewal.dart';
import 'login_graph.dart';
import 'server_fields.dart';
import 'account_password_visibility.dart';
import 'reminders.dart';
import 'totp.dart';

class AccountDetails extends StatefulWidget {
  const AccountDetails({
    super.key,
    required this.account,
    required this.platform,
    this.accounts = const [],
    this.vault,
    this.onChanged,
    this.maskPasswords = true,
    this.backgroundCount = 0,
    this.onOpenAccount,
    this.onEdit,
    this.onDelete,
    this.scrollController,
    this.assetId,
    this.embedded = false,
    this.onClose,
  });

  final ScrollController? scrollController;
  final VaultAccount account;
  final List<VaultAccount> accounts;
  final VaultController? vault;
  final VoidCallback? onChanged;
  final bool maskPasswords;
  final int backgroundCount;
  final ValueChanged<VaultAccount>? onOpenAccount;
  final String? assetId;
  final VaultPlatform platform;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final bool embedded;
  final VoidCallback? onClose;

  @override
  State<AccountDetails> createState() => _AccountDetailsState();
}

class _AccountDetailsState extends State<AccountDetails>
    with WidgetsBindingObserver, AccountPasswordVisibility<AccountDetails> {
  Timer? _expiryTimer;

  @override
  void initState() {
    super.initState();
    _watchExpiry();
  }

  void _watchExpiry() {
    _expiryTimer?.cancel();
    final account = widget.account;
    final now = DateTime.now();
    final upcoming = [
      if (account.expiresAt != null)
        expiryBoundary(account.expiresAt!, dateOnly: account.expiryDateOnly),
      for (final a in account.assets)
        if (a.expiresAt != null)
          expiryBoundary(a.expiresAt!, dateOnly: a.expiryDateOnly),
    ].where((date) => date.isAfter(now)).toList()..sort();
    if (upcoming.isNotEmpty) {
      _expiryTimer = Timer(upcoming.first.difference(now), () {
        setState(() {});
        _watchExpiry();
      });
    }
  }

  @override
  void didUpdateWidget(AccountDetails oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.backgroundCount != widget.backgroundCount ||
        oldWidget.maskPasswords != widget.maskPasswords ||
        oldWidget.account.id != widget.account.id ||
        oldWidget.account.password != widget.account.password ||
        oldWidget.assetId != widget.assetId) {
      resetPasswordVisibility();
    }
    if (oldWidget.account != widget.account) {
      _watchExpiry();
    }
  }

  @override
  void dispose() {
    _expiryTimer?.cancel();
    super.dispose();
  }

  Future<void> _copy(String value, String label) =>
      copyAccountValue(context, value, label);

  Widget _row(
    String label,
    String text, {
    String? copy,
    bool selectable = false,
    Widget? action,
    bool last = false,
  }) => Column(
    children: [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        child: Row(
          crossAxisAlignment: selectable
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(fontSize: 12, color: slate),
                  ),
                  const SizedBox(height: 5),
                  if (selectable)
                    _SelectableNote(
                      key: ObjectKey(text),
                      text: text,
                      onCopy: (value) => _copy(value, label),
                    )
                  else
                    Text(
                      text,
                      style: const TextStyle(fontSize: 16, color: ink),
                    ),
                ],
              ),
            ),
            ?action,
            if (copy != null)
              IconButton(
                onPressed: () => _copy(copy, label),
                icon: const Icon(Icons.copy_outlined, size: 19),
                tooltip: '复制$label',
              ),
          ],
        ),
      ),
      if (!last)
        const Divider(height: 1, indent: 18, endIndent: 18, color: line),
    ],
  );

  List<Widget> _section(String title, List<Widget> contents) => [
    const SizedBox(height: 24),
    Text(
      title,
      style: const TextStyle(
        color: ink,
        fontWeight: FontWeight.w700,
        fontSize: 16,
      ),
    ),
    const SizedBox(height: 10),
    Material(
      color: Colors.white,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: line),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(children: contents),
    ),
  ];

  Widget _expiryStatus(DateTime date, bool dateOnly) {
    final expired = !DateTime.now().isBefore(
      expiryBoundary(date, dateOnly: dateOnly),
    );
    return Text(
      expired ? '已到期' : '待到期',
      style: TextStyle(
        color: expired ? const Color(0xFF9E4B27) : leaf,
        fontWeight: FontWeight.w600,
      ),
    );
  }

  Widget _asset(VaultAsset a, {required bool last}) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 3),
        child: Row(
          children: [
            const Icon(Icons.inventory_2_outlined, size: 18, color: leaf),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                a.name,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: ink,
                ),
              ),
            ),
          ],
        ),
      ),
      if (a.notes.isNotEmpty)
        _row('资产备注', a.notes, copy: a.notes, selectable: true, last: true),
      if (a.notes.isNotEmpty) ServerCopyActions(notes: a.notes),
      if (a.memoId != null && widget.vault != null)
        AssetMemo(
          vault: widget.vault!,
          memoId: a.memoId,
          onChanged: widget.onChanged,
        ),
      if (a.expiresAt != null)
        _row(
          '到期时间',
          displayExpiry(a.expiresAt!, dateOnly: a.expiryDateOnly),
          action: _expiryStatus(a.expiresAt!, a.expiryDateOnly),
          last: true,
        ),
      if (a.expiresAt != null && a.advanceReminder != AssetAdvanceReminder.none)
        _row('到期前提醒', a.advanceReminder.label, last: true),
      if (a.expiresAt != null && widget.vault != null)
        Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: AssetRenewal(
              key: ValueKey('renew-${a.id}'),
              vault: widget.vault!,
              accountId: widget.account.id,
              asset: a,
              onChanged: widget.onChanged,
            ),
          ),
        ),
      const SizedBox(height: 9),
      if (!last) const Divider(height: 1, color: line),
    ],
  );

  Widget _accountLink(VaultAccount account, {required bool provider}) {
    final description = [
      if (account.label.isNotEmpty) account.label,
      if (account.username.isNotEmpty && account.username != account.label)
        account.username,
    ].join(' · ');
    final open = widget.onOpenAccount;
    return ListTile(
      key: ValueKey('linked-account-${account.id}'),
      leading: const Icon(Icons.link, color: leaf),
      title: Text(provider ? '使用 ${account.platform} 登录' : account.platform),
      subtitle: description.isEmpty ? null : Text(description),
      trailing: open == null ? null : const Icon(Icons.chevron_right),
      onTap: open == null ? null : () => open(account),
    );
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.account;
    final expiry = a.expiresAt;
    final platform = widget.platform.name;
    final linked = a.loginAccountId != null;
    final provider = linked
        ? widget.accounts
              .where((entry) => entry.id == a.loginAccountId)
              .firstOrNull
        : null;
    final dependents = widget.accounts
        .where((entry) => entry.loginAccountId == a.id && entry.id != a.id)
        .toList();
    final accountName = accountTitle(a, loginAccount: provider);
    if (widget.assetId case final assetId?) {
      final asset = a.assets.where((item) => item.id == assetId).firstOrNull;
      return Scaffold(
        appBar: AppBar(
          leading: widget.onClose == null
              ? null
              : BackButton(onPressed: widget.onClose),
          title: const Text('资产详情'),
        ),
        body: asset == null
            ? const Center(child: Text('这项资产已移除'))
            : SafeArea(
                child: ListView(
                  controller: widget.scrollController,
                  padding: const EdgeInsets.all(20),
                  children: [
                    Text('$platform · $accountName'),
                    const SizedBox(height: 16),
                    ..._section('账户资产', [_asset(asset, last: true)]),
                  ],
                ),
              ),
      );
    }
    final actions = [
      if (widget.onEdit != null)
        IconButton(
          tooltip: '编辑账户',
          onPressed: widget.onEdit,
          icon: const Icon(Icons.edit_outlined),
        ),
      if (widget.onDelete case final remove?)
        PopupMenuButton<String>(
          tooltip: '更多操作',
          onSelected: (_) => remove(),
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'delete', child: Text('删除账户')),
          ],
        ),
    ];
    final body = ListView(
      controller: widget.scrollController,
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 36),
      children: [
        Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: const Color(0xFFE0ECE3),
                        borderRadius: BorderRadius.circular(15),
                      ),
                      child: Text(
                        platform.characters.isEmpty
                            ? '账'
                            : platform.characters.first.toUpperCase(),
                        style: const TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w700,
                          color: leaf,
                        ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            accountName,
                            style: const TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.w700,
                              color: ink,
                            ),
                          ),
                          Text(platform, style: const TextStyle(color: slate)),
                        ],
                      ),
                    ),
                    if (widget.embedded) ...actions,
                  ],
                ),
                ..._section('登录凭据', [
                  if (provider != null)
                    _accountLink(provider, provider: true)
                  else if (linked)
                    ListTile(
                      leading: const Icon(Icons.link_off),
                      title: const Text('关联登录账户不可用'),
                      subtitle: const Text('请检查同步状态，或编辑此账户重新关联。'),
                      onTap: widget.onEdit,
                    ),
                  if (linked &&
                      (a.username.isNotEmpty ||
                          a.password.isNotEmpty ||
                          a.website.isNotEmpty))
                    const Divider(height: 1, indent: 18, endIndent: 18),
                  if (!linked || a.username.isNotEmpty)
                    _row(
                      '用户名 / 邮箱',
                      a.username.isEmpty ? '未设置' : a.username,
                      copy: a.username.isEmpty ? null : a.username,
                      last: linked && a.password.isEmpty && a.website.isEmpty,
                    ),
                  if (!linked || a.password.isNotEmpty)
                    _row(
                      linked ? '本平台密码' : '密码',
                      a.password.isEmpty
                          ? '未设置'
                          : widget.maskPasswords && !passwordRevealed
                          ? '********'
                          : a.password,
                      action: widget.maskPasswords && a.password.isNotEmpty
                          ? passwordEye
                          : null,
                      copy: a.password.isEmpty ? null : a.password,
                      last: a.website.isEmpty,
                    ),
                  if (a.website.isNotEmpty)
                    _row('网址', a.website, copy: a.website, last: true),
                ]),
                if (provider != null || dependents.isNotEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: LoginGraphButton(
                      selected: a,
                      accounts: widget.accounts,
                      onOpen: widget.onOpenAccount,
                    ),
                  ),
                if (a.otpauthUri?.isNotEmpty ?? false)
                  ..._section('双重验证', [
                    _TotpCode(
                      uri: a.otpauthUri!,
                      onCopy: (value) => _copy(value, '验证码'),
                    ),
                  ]),
                if (expiry != null)
                  ..._section('到期提醒', [
                    _row(
                      a.expiryLabel.isEmpty ? '账户' : a.expiryLabel,
                      displayExpiry(expiry, dateOnly: a.expiryDateOnly),
                      last: true,
                      action: _expiryStatus(expiry, a.expiryDateOnly),
                    ),
                  ]),
                if (a.assets.isNotEmpty)
                  ..._section('账户资产', [
                    for (var i = 0; i < a.assets.length; i++)
                      _asset(a.assets[i], last: i == a.assets.length - 1),
                  ]),
                if (a.notes.isNotEmpty)
                  ..._section('备注', [
                    Padding(
                      padding: const EdgeInsets.all(18),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(a.notes),
                      ),
                    ),
                    ServerCopyActions(notes: a.notes),
                  ]),
                if (dependents.isNotEmpty)
                  ..._section('使用此账户登录的平台', [
                    for (final entry in dependents)
                      _accountLink(entry, provider: false),
                  ]),
              ],
            ),
          ),
        ),
      ],
    );
    return widget.embedded
        ? body
        : Scaffold(
            appBar: AppBar(
              leading: widget.onClose == null
                  ? null
                  : BackButton(onPressed: widget.onClose),
              title: const Text('账户详情'),
              actions: actions,
            ),
            body: SafeArea(child: body),
          );
  }
}

class _SelectableNote extends StatefulWidget {
  const _SelectableNote({super.key, required this.text, required this.onCopy});

  final String text;
  final ValueChanged<String> onCopy;

  @override
  State<_SelectableNote> createState() => _SelectableNoteState();
}

class _SelectableNoteState extends State<_SelectableNote> {
  String? _selected;

  void _copySelection() {
    final value = _selected;
    if (value != null && value.isNotEmpty) widget.onCopy(value);
  }

  // Both keyboard shortcuts and the selection menu must use the vault clipboard.
  @override
  Widget build(BuildContext context) => Actions(
    actions: {
      CopySelectionTextIntent: CallbackAction<CopySelectionTextIntent>(
        onInvoke: (intent) {
          if (!intent.collapseSelection) _copySelection();
          return null;
        },
      ),
    },
    child: SelectionArea(
      onSelectionChanged: (content) => _selected = content?.plainText,
      contextMenuBuilder: (context, region) =>
          AdaptiveTextSelectionToolbar.buttonItems(
            anchors: region.contextMenuAnchors,
            buttonItems: [
              for (final item in region.contextMenuButtonItems)
                if (item.type == ContextMenuButtonType.copy)
                  item.copyWith(
                    onPressed: () {
                      _copySelection();
                      region.hideToolbar(false);
                    },
                  )
                else if (item.type == ContextMenuButtonType.selectAll)
                  item,
            ],
          ),
      child: Text(
        widget.text,
        style: const TextStyle(fontSize: 16, color: ink),
      ),
    ),
  );
}

class _TotpCode extends StatefulWidget {
  const _TotpCode({required this.uri, required this.onCopy});

  final String uri;
  final ValueChanged<String> onCopy;

  @override
  State<_TotpCode> createState() => _TotpCodeState();
}

class _TotpCodeState extends State<_TotpCode> {
  late final Timer _tick;
  TotpCredential? _credential;

  @override
  void initState() {
    super.initState();
    _parse();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void didUpdateWidget(_TotpCode oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uri != widget.uri) _parse();
  }

  void _parse() {
    try {
      _credential = TotpCredential.parse(widget.uri);
    } on FormatException {
      _credential = null;
    }
  }

  @override
  void dispose() {
    _tick.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final config = _credential;
    if (config == null) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Text('密钥无效，请重新绑定'),
      );
    }
    final now = DateTime.now();
    final code = config.codeAt(now);
    final mid = code.length ~/ 2;
    final remaining = config.remainingAt(now);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          SizedBox(
            width: 42,
            height: 42,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox.expand(
                  child: CircularProgressIndicator(
                    value: remaining / config.period,
                    strokeWidth: 3,
                    color: leaf,
                    backgroundColor: const Color(0xFFE0ECE3),
                  ),
                ),
                Text(
                  '$remaining',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: leaf,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                '${code.substring(0, mid)} ${code.substring(mid)}',
                style: const TextStyle(
                  fontSize: 26,
                  letterSpacing: 2,
                  color: ink,
                  fontWeight: FontWeight.w700,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: '复制验证码',
            onPressed: () => widget.onCopy(config.codeAt(DateTime.now())),
            icon: const Icon(Icons.copy_outlined, size: 20),
          ),
        ],
      ),
    );
  }
}
