import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'dart:async';
import 'package:flutter/foundation.dart';
import '../accounts/quick_account_row.dart';
import 'platform_jump.dart';
import 'platform_support.dart';
import 'pinyin_search.dart';
import 'l10n.dart';
import 'package:flutter/material.dart';
import '../plugins/app_privacy_menu.dart';
import '../accounts/reminders.dart';
import '../vault/vault.dart';
import 'style.dart';

bool get usesQuickPlatforms =>
    isAndroidDevice ||
    defaultTargetPlatform == TargetPlatform.iOS ||
    defaultTargetPlatform == TargetPlatform.macOS;

String accountTitle(VaultAccount account, {VaultAccount? loginAccount}) {
  if (account.label.isNotEmpty) return account.label;
  if (account.username.isNotEmpty) return account.username;
  if (loginAccount != null) return accountTitle(loginAccount);
  return '未命名账户';
}

String _assetTitle(VaultAsset asset) =>
    asset.name.trim().isEmpty ? '未命名资产' : asset.name;

class _Deadline {
  _Deadline(this.account, this.asset, VaultAccount? provider)
    : owner = accountTitle(account, loginAccount: provider);
  final VaultAccount account;
  final VaultAsset? asset;
  final String owner;
  DateTime get date => asset?.expiresAt ?? account.expiresAt!;
  bool get dateOnly => asset?.expiryDateOnly ?? account.expiryDateOnly;
  DateTime get boundary => expiryBoundary(date, dateOnly: dateOnly);
  String get title => asset == null ? owner : _assetTitle(asset!);
}

class VaultLibrary extends StatefulWidget {
  const VaultLibrary({
    super.key,
    this.scrollController,
    this.initialQuery = '',
    this.initialJumpPosition = Alignment.centerLeft,
    this.onJumpMoved,
    this.onQuery,
    this.privacyMenu,
    required this.vault,
    required this.expiries,
    required this.platform,
    required this.onPlatform,
    required this.onManagePlatform,
    required this.onAddAccount,
    required this.onAccount,
    this.onAsset,
    required this.canAskNotifications,
    required this.notificationMessage,
    required this.onEnableNotifications,
  });

  final ScrollController? scrollController;
  final String initialQuery;
  final Alignment initialJumpPosition;
  final ValueChanged<Alignment>? onJumpMoved;
  final ValueChanged<String>? onQuery;
  final AppPrivacyMenu? privacyMenu;
  final VaultController vault;
  final bool expiries, canAskNotifications;
  final String notificationMessage;
  final VaultPlatform? platform;
  final ValueChanged<VaultPlatform?> onPlatform;
  final ValueChanged<VaultPlatform?> onManagePlatform;
  final VoidCallback onAddAccount, onEnableNotifications;
  final ValueChanged<VaultAccount> onAccount;
  final void Function(VaultAccount, VaultAsset)? onAsset;

  @override
  VaultLibraryState createState() => VaultLibraryState();
}

class VaultLibraryState extends State<VaultLibrary>
    with WidgetsBindingObserver {
  late final search = TextEditingController(text: widget.initialQuery);
  final searchFocus = FocusNode();
  Future<void>? _pendingMenuCheck;
  late String query = widget.initialQuery.trim().toLowerCase();
  final _searchIndex = LibrarySearch();
  final _fallback = ScrollController();
  ScrollController get _controller => widget.scrollController ?? _fallback;
  final _anchors = <String, GlobalKey>{};
  final _expanded = GlobalKey();
  Timer? _flash;
  String? _highlight;

  @override
  void didUpdateWidget(VaultLibrary oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.platform?.id != oldWidget.platform?.id &&
        widget.platform != null &&
        usesQuickPlatforms) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_controller.hasClients) return;
        final box = _expanded.currentContext?.findRenderObject();
        if (box == null || !box.attached) return;
        final position = _controller.position;
        // Keep an already-visible header still unless its actions are below the fold.
        final target = RenderAbstractViewport.of(
          box,
        ).getOffsetToReveal(box, 0).offset;
        final top = target - position.pixels;
        if (top < 0 || top + 210 > position.viewportDimension) {
          _controller.jumpTo(target.clamp(0.0, position.maxScrollExtent));
        }
      });
    }
  }

  void _jump(String key) {
    final anchor = _anchors[key]?.currentContext;
    if (anchor == null) return;
    searchFocus.unfocus();
    Scrollable.ensureVisible(anchor, alignment: 0);
    _flash?.cancel();
    setState(() => _highlight = key);
    _flash = Timer(const Duration(milliseconds: 950), () {
      if (mounted) setState(() => _highlight = null);
    });
  }

  @override
  void initState() {
    super.initState();
    if (AppPrivacyMenu.included) WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      clearMenuCandidate();
    }
  }

  bool get _hasMenu => AppPrivacyMenu.included && widget.privacyMenu != null;

  void clearMenuCandidate() {
    if (_hasMenu && widget.privacyMenu!.isPossiblePrefix(search.text)) {
      _clearSearch();
    }
  }

  void focusFilter() {
    if (_controller.hasClients) _controller.jumpTo(0);
    searchFocus.requestFocus();
    search.selection = TextSelection(
      baseOffset: 0,
      extentOffset: search.text.length,
    );
  }

  void clearFilter() => _clearSearch();

  void _clearSearch() {
    if (_hasMenu) widget.privacyMenu!.cancelLookup();
    search.clear();
    widget.onQuery?.call('');
    _searchIndex.clear();
    setState(() => query = '');
  }

  void _searchChanged(String value) {
    widget.onQuery?.call(value);
    if (value.isEmpty) _searchIndex.clear();
    setState(() => query = value.toLowerCase().trim());
    if (_hasMenu) _pendingMenuCheck = _checkMenus(value);
  }

  Future<void>? get pendingMenuCheck => _pendingMenuCheck;

  Future<void> _checkMenus(String value) async {
    final menu = widget.privacyMenu!;
    final wasCandidate = menu.isPossiblePrefix(value);
    final accepted = await menu.match(context, value);
    if (!mounted || search.text != value || widget.privacyMenu != menu) return;
    if (accepted) {
      _clearSearch();
      searchFocus.unfocus();
    } else if (wasCandidate && !menu.isPossiblePrefix(value)) {
      // During startup the plugin may still be reading its local settings.
      // Persist the current filter only after ruling out a menu password.
      widget.onQuery?.call(value);
    }
  }

  @override
  void dispose() {
    if (_hasMenu) widget.privacyMenu!.cancelLookup();
    if (AppPrivacyMenu.included) WidgetsBinding.instance.removeObserver(this);
    _flash?.cancel();
    _fallback.dispose();
    search.dispose();
    searchFocus.dispose();
    super.dispose();
  }

  bool matches(Iterable<String> fields) =>
      fields.any((value) => _searchIndex.matches(value, query));

  bool _matchesAsset(VaultAsset asset) => matches([asset.name, asset.notes]);

  @override
  Widget build(BuildContext context) {
    final platform = widget.platform;
    final all = widget.vault.accounts;
    final platforms = widget.vault.platforms;
    final byPlatform = <String, List<VaultAccount>>{};
    final byId = <String, VaultAccount>{};
    for (final account in all) {
      (byPlatform[account.platformId] ??= []).add(account);
      byId[account.id] = account;
    }
    bool matchesAccount(VaultAccount account) {
      final provider = byId[account.loginAccountId];
      return matches([
            account.platform,
            account.label,
            account.username,
            account.website,
            account.notes,
            if (provider != null) ...[
              provider.platform,
              provider.label,
              provider.username,
            ],
          ]) ||
          account.assets.any(_matchesAsset);
    }

    final accounts = (byPlatform[platform?.id] ?? const <VaultAccount>[]);
    final quick = usesQuickPlatforms && !widget.expiries;
    final showingPlatforms = !widget.expiries && (quick || platform == null);
    final deadlines = <_Deadline>[
      if (widget.expiries)
        for (final a in all) ...[
          if (a.expiresAt != null) _Deadline(a, null, byId[a.loginAccountId]),
          for (final asset in a.assets)
            if (asset.expiresAt != null)
              _Deadline(a, asset, byId[a.loginAccountId]),
        ],
    ]..sort((a, b) => a.boundary.compareTo(b.boundary));
    final now = DateTime.now();
    final expired = deadlines.where((d) => !d.boundary.isAfter(now)).length;
    final visiblePlatforms = showingPlatforms
        ? platforms
              .where(
                (p) =>
                    p.matchesName(query) ||
                    (byPlatform[p.id] ?? []).any(matchesAccount),
              )
              .toList()
        : const <VaultPlatform>[];
    final visibleAccounts = accounts.where(matchesAccount).toList();
    final visibleDeadlines = deadlines
        .where(
          (d) => matches([
            d.title,
            d.owner,
            if (d.asset case final asset?) asset.notes,
            d.account.platform,
            d.account.label,
            d.account.username,
          ]),
        )
        .toList();
    final count = widget.expiries
        ? visibleDeadlines.length
        : showingPlatforms
        ? visiblePlatforms.length
        : visibleAccounts.length;
    final header = widget.expiries
        ? '到期清单'
        : (quick ? null : platform?.name) ?? '我的平台';
    final subheading = widget.expiries
        ? '$expired 项已到期 · ${deadlines.length - expired} 项有效'
        : showingPlatforms
        ? '${platforms.length} 个平台 · ${all.length} 个账户'
        : '${accounts.length} 个账户 · ${accounts.fold<int>(0, (sum, a) => sum + a.assets.length)} 项资产';
    final wide = MediaQuery.sizeOf(context).width >= 780;
    final horizontal = wide ? 38.0 : 20.0;
    final groups = <String>{};
    final chunks = <Widget>[];
    if (quick && count > 0) {
      Widget card(int i, {String? anchor}) {
        final p = visiblePlatforms[i];
        final attached = byPlatform[p.id] ?? const <VaultAccount>[];
        final open = platform?.id == p.id;
        return Padding(
          key: anchor == null
              ? ValueKey(p.id)
              : _anchors.putIfAbsent(anchor, GlobalKey.new),
          padding: EdgeInsets.symmetric(horizontal: horizontal),
          child: _tile(
            headerKey: open ? _expanded : null,
            icon: open ? Icons.folder_open_outlined : Icons.folder_outlined,
            title: p.name,
            subtitle: tr(
              '${attached.length} 个账户',
              englishCount(attached.length, 'account'),
            ),
            onTap: () => widget.onPlatform(open ? null : p),
            assetOwners: attached,
            accountsById: byId,
            highlighted: anchor != null && _highlight == anchor,
            expanded: open,
            body: open
                ? Column(
                    children: [
                      const Divider(height: 1),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: TextButton.icon(
                                  key: const ValueKey('add-account'),
                                  onPressed: widget.onAddAccount,
                                  icon: const Icon(Icons.add, size: 18),
                                  label: Text(tr('添加账户', 'Add account')),
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: tr('管理平台', 'Manage platform'),
                              onPressed: () => widget.onManagePlatform(p),
                              icon: const Icon(Icons.more_horiz),
                            ),
                          ],
                        ),
                      ),
                      for (final a in attached)
                        if (p.matchesName(query) || matchesAccount(a))
                          QuickAccountRow(
                            key: ValueKey('quick-${a.id}'),
                            account: a,
                            provider: byId[a.loginAccountId],
                            onOpen: () => widget.onAccount(a),
                          ),
                    ],
                  )
                : null,
          ),
        );
      }

      // Keep only the jump targets and expanded card mounted off screen.
      // Their render boxes let us reveal a group without guessing row heights.
      int start = 0;
      void lazyUntil(int end) {
        final first = start;
        if (first < end) {
          chunks.add(
            SliverList.builder(
              itemCount: end - first,
              itemBuilder: (_, index) => card(first + index),
            ),
          );
        }
      }

      for (var i = 0; i < count; i++) {
        final p = visiblePlatforms[i];
        final group = p.indexKey;
        final first = group != null && groups.add(group);
        if (!first && p.id != platform?.id) continue;
        lazyUntil(i);
        chunks.add(
          SliverToBoxAdapter(
            key: ValueKey('platform-${p.id}'),
            child: card(i, anchor: first ? group : null),
          ),
        );
        start = i + 1;
      }
      lazyUntil(count);
    }
    final view = CustomScrollView(
      controller: _controller,
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            horizontal,
            wide ? 36 : 16,
            horizontal,
            12,
          ),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!showingPlatforms && !widget.expiries)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: TextButton.icon(
                      onPressed: () => widget.onPlatform(null),
                      icon: const Icon(Icons.arrow_back, size: 18),
                      label: const Text('返回平台列表'),
                    ),
                  ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        header,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: ink,
                          fontSize: wide ? 33 : 27,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (!showingPlatforms &&
                        !widget.expiries &&
                        platform != null)
                      IconButton(
                        tooltip: '管理平台',
                        onPressed: () => widget.onManagePlatform(platform),
                        icon: const Icon(Icons.more_horiz),
                      ),
                    if (!widget.expiries)
                      FilledButton.icon(
                        key: ValueKey(
                          showingPlatforms ? 'add-platform' : 'add-account',
                        ),
                        onPressed: showingPlatforms
                            ? () => widget.onManagePlatform(null)
                            : widget.onAddAccount,
                        icon: const Icon(Icons.add, size: 18),
                        label: Text(showingPlatforms ? '添加平台' : '添加账户'),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(subheading, style: const TextStyle(color: slate)),
                const SizedBox(height: 20),
                if (showingPlatforms ||
                    (widget.expiries
                            ? deadlines.length
                            : showingPlatforms
                            ? platforms.length
                            : accounts.length) >
                        0)
                  TextField(
                    controller: search,
                    focusNode: searchFocus,
                    onTapOutside: (_) => searchFocus.unfocus(),
                    onChanged: _searchChanged,
                    textInputAction: _hasMenu ? TextInputAction.search : null,
                    enableIMEPersonalizedLearning: !_hasMenu,
                    autocorrect: !_hasMenu,
                    smartQuotesType: _hasMenu ? SmartQuotesType.disabled : null,
                    smartDashesType: _hasMenu ? SmartDashesType.disabled : null,
                    decoration: InputDecoration(
                      prefixIcon:
                          defaultTargetPlatform == TargetPlatform.macOS && quick
                          ? Tooltip(
                              message: tr(
                                '⌘F 搜索 · ⌘K 快速查找',
                                '⌘F Filter · ⌘K Quick find',
                              ),
                              child: const Icon(Icons.search),
                            )
                          : const Icon(Icons.search),
                      hintText: widget.expiries
                          ? '搜索到期项目'
                          : showingPlatforms
                          ? '搜索平台、账户或资产'
                          : '搜索该平台的账户或资产',
                      suffixIcon: query.isEmpty
                          ? null
                          : IconButton(
                              tooltip: '清除搜索',
                              icon: const Icon(Icons.close),
                              onPressed: _clearSearch,
                            ),
                    ),
                  ),
                if (widget.expiries &&
                    widget.canAskNotifications &&
                    deadlines.isNotEmpty)
                  TextButton.icon(
                    onPressed: widget.onEnableNotifications,
                    icon: const Icon(Icons.notifications_outlined),
                    label: const Text('启用这台设备的到期通知'),
                  ),
                if (widget.expiries && widget.notificationMessage.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(widget.notificationMessage),
                  ),
              ],
            ),
          ),
        ),
        if (chunks.isNotEmpty)
          ...chunks
        else
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: horizontal),
            sliver: count == 0
                ? SliverToBoxAdapter(child: _empty(showingPlatforms))
                : SliverList.builder(
                    itemCount: count,
                    itemBuilder: (context, i) {
                      if (widget.expiries) {
                        final d = visibleDeadlines[i];
                        final a = d.account;
                        final isExpired = !d.boundary.isAfter(now);
                        final trail = d.asset == null ? a.expiryLabel : d.owner;
                        return _tile(
                          icon: d.asset == null
                              ? Icons.person_outline
                              : Icons.inventory_2_outlined,
                          title: d.title,
                          subtitle:
                              '${a.platform} · $trail\n${displayExpiry(d.date, dateOnly: d.dateOnly)}',
                          expired: isExpired,
                          onTap: () => widget.onAccount(a),
                        );
                      }
                      if (showingPlatforms) {
                        final p = visiblePlatforms[i];
                        final attached = byPlatform[p.id] ?? [];
                        return _tile(
                          icon: Icons.folder_outlined,
                          title: p.name,
                          subtitle: '${attached.length} 个账户',
                          onTap: () => widget.onPlatform(p),
                          assetOwners: attached,
                          accountsById: byId,
                        );
                      }
                      final a = visibleAccounts[i];
                      final provider = byId[a.loginAccountId];
                      final text = [
                        if (provider != null)
                          '使用 ${provider.platform} 登录'
                        else if (a.loginAccountId != null)
                          '关联登录账户不可用',
                        if (provider != null &&
                            (a.label.isNotEmpty || a.username.isNotEmpty))
                          accountTitle(provider),
                        if (a.label.isNotEmpty && a.username.isNotEmpty)
                          a.username,
                        if (a.otpauthUri?.isNotEmpty ?? false) '2FA',
                        '${a.assets.length} 项资产',
                      ].join(' · ');
                      return _tile(
                        icon: Icons.key_rounded,
                        title: accountTitle(a, loginAccount: provider),
                        subtitle: text,
                        onTap: () => widget.onAccount(a),
                        assetOwners: [a],
                      );
                    },
                  ),
          ),
        const SliverToBoxAdapter(child: SizedBox(height: 36)),
      ],
    );
    return quick
        ? PlatformJump(
            groups: groups,
            onSelected: _jump,
            initialPosition: widget.initialJumpPosition,
            onMoved: widget.onJumpMoved,
            child: view,
          )
        : view;
  }

  Widget _empty(bool showingPlatforms) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 44),
    decoration: BoxDecoration(
      color: Colors.white,
      border: Border.all(color: line),
      borderRadius: BorderRadius.circular(16),
    ),
    child: Column(
      children: [
        Icon(
          query.isNotEmpty
              ? Icons.search_off
              : widget.expiries
              ? Icons.event_available_outlined
              : showingPlatforms
              ? Icons.folder_outlined
              : Icons.key_rounded,
          color: leaf,
          size: 36,
        ),
        const SizedBox(height: 12),
        Text(
          query.isNotEmpty
              ? '没有匹配的结果'
              : widget.expiries
              ? '还没有设置到期时间'
              : showingPlatforms
              ? '还没有平台'
              : '该平台还没有账户',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
        ),
        if (query.isEmpty) ...[
          const SizedBox(height: 6),
          Text(
            widget.expiries
                ? '为账户或资产填写有效期后，就能在这里查看。'
                : showingPlatforms
                ? '先添加一个平台，再为它保存账户。'
                : '添加账户后，可以分别设置验证码和资产。',
            textAlign: TextAlign.center,
            style: const TextStyle(color: slate),
          ),
        ],
      ],
    ),
  );

  Widget _tile({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    List<VaultAccount> assetOwners = const [],
    Map<String, VaultAccount> accountsById = const {},
    bool expired = false,
    bool highlighted = false,
    bool? expanded,
    Key? headerKey,
    Widget? body,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(13),
        side: BorderSide(
          color: highlighted || expanded == true ? leaf : line,
          width: highlighted ? 2 : 1,
        ),
      ),
      child: Column(
        children: [
          ListTile(
            key: headerKey,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 5,
            ),
            leading: CircleAvatar(
              backgroundColor: const Color(0xffe5efe6),
              foregroundColor: leaf,
              child: Icon(icon),
            ),
            title: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              subtitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: expanded != null
                ? Icon(
                    expanded ? Icons.expand_less : Icons.expand_more,
                    color: slate,
                  )
                : expired
                ? const Text('已到期', style: TextStyle(color: Color(0xff994c27)))
                : const Icon(Icons.chevron_right_rounded, color: slate),
            onTap: onTap,
          ),
          ?body,
          if (query.isNotEmpty)
            for (final account in assetOwners)
              for (final asset in account.assets.where(_matchesAsset))
                _assetResult(
                  account,
                  asset,
                  accountsById[account.loginAccountId],
                ),
        ],
      ),
    ),
  );

  Widget _assetResult(
    VaultAccount account,
    VaultAsset asset,
    VaultAccount? provider,
  ) => ListTile(
    dense: true,
    contentPadding: const EdgeInsets.only(left: 24, right: 14),
    leading: const Icon(Icons.inventory_2_outlined, size: 20, color: leaf),
    title: Text(
      _assetTitle(asset),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
    subtitle: widget.platform?.id != account.platformId
        ? Text(
            accountTitle(account, loginAccount: provider),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          )
        : null,
    trailing: const Icon(Icons.chevron_right_rounded, color: slate),
    onTap: () {
      final open = widget.onAsset;
      if (open != null) {
        open(account, asset);
      } else {
        widget.onAccount(account);
      }
    },
  );
}

class PlatformDialog extends StatefulWidget {
  const PlatformDialog({super.key, required this.vault, this.platform});
  final VaultController vault;
  final VaultPlatform? platform;
  @override
  State<PlatformDialog> createState() => _PlatformDialogState();
}

class _PlatformDialogState extends State<PlatformDialog> {
  late final name = TextEditingController(text: widget.platform?.name);
  String? error;
  bool saving = false, deleting = false;
  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (saving || !widget.vault.unlocked) return;
    final value = name.text.trim();
    if (!deleting && value.isEmpty) {
      setState(() => error = '请输入平台名称。');
      return;
    }
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final p = widget.platform;
      if (deleting && p != null) {
        await widget.vault.deletePlatform(p.id);
        if (mounted) Navigator.pop(context, true);
      } else {
        final next = VaultPlatform(
          id: p?.id ?? VaultPlatform.newId(),
          name: value,
        );
        await widget.vault.savePlatform(next);
        if (mounted) Navigator.pop(context, next);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          saving = false;
          error = displayError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.platform;
    final empty =
        p != null && !widget.vault.accounts.any((a) => a.platformId == p.id);
    return AlertDialog(
      title: Text(
        deleting
            ? '删除这个空平台？'
            : p == null
            ? '添加平台'
            : '管理平台',
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (deleting)
            Text('「${p?.name}」将从所有同步设备移除。')
          else
            TextField(
              key: const ValueKey('platform-name'),
              controller: name,
              autofocus: true,
              enabled: !saving,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
              decoration: const InputDecoration(
                labelText: '平台名称',
                hintText: '例如 Apple 或 GitHub',
              ),
            ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
      actions: [
        if (empty && !deleting)
          TextButton(
            onPressed: saving ? null : () => setState(() => deleting = true),
            child: const Text('删除平台'),
          ),
        TextButton(
          onPressed: saving ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('save-platform'),
          onPressed: saving ? null : _submit,
          child: Text(
            deleting
                ? '确认删除'
                : p == null
                ? '创建平台'
                : '保存',
          ),
        ),
      ],
    );
  }
}
