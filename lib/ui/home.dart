import 'vault_health.dart';
import 'devices.dart';
import 'package:flutter/services.dart';
import 'quick_find.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import '../plugins/app_privacy_menu.dart';
import 'package:flutter/material.dart';
import 'vault_resume_location.dart';
import '../accounts/account_details.dart';
import '../accounts/account_editor.dart';
import '../accounts/reminders.dart';
import '../notes/notes_page.dart';
import '../vault/vault.dart';
import 'settings.dart';
import 'library.dart';
import 'ios_back_swipe.dart';
import 'style.dart';
import 'platform_support.dart';

class VaultHome extends StatefulWidget {
  const VaultHome({
    super.key,
    required this.vault,
    required this.onLock,
    this.autoLockEnabled = true,
    this.locking = false,
    this.backgroundCount = 0,
    this.onToggleAutoLock,
    this.resumeLocation,
    this.expiryWidgetLink,
    this.editorResume,
    required this.openedFromICloud,
  });
  final VaultController vault;
  final VaultResumeLocation? resumeLocation;
  final ValueNotifier<bool>? expiryWidgetLink;
  final AccountEditorResume? editorResume;
  final VoidCallback onLock;
  final bool autoLockEnabled, locking;
  final int backgroundCount;
  final Future<void> Function(bool)? onToggleAutoLock;
  final bool openedFromICloud;
  @override
  State<VaultHome> createState() => _VaultHomeState();
}

class _VaultHomeState extends State<VaultHome> with WidgetsBindingObserver {
  final primaryLibrary = GlobalKey<VaultLibraryState>();
  final qiniuRoute = ForegroundPluginRoute();
  final aiRoute = ForegroundPluginRoute();
  late final privacyMenu =
      AppPrivacyMenu.included && defaultTargetPlatform == TargetPlatform.iOS
      ? (AppPrivacyMenu()..addListener(_menuChanged))
      : null;

  void _menuChanged() {
    if (mounted) setState(() {});
  }

  void _concealPluginMenus() {
    privacyMenu?.conceal();
    qiniuRoute.close();
    aiRoute.close();
    _transientFilter = null;
    primaryLibrary.currentState?.clearMenuCandidate();
  }

  late final location = widget.resumeLocation ?? VaultResumeLocation();
  late final draftSession = widget.editorResume ?? AccountEditorResume();
  Future<VaultEditorDraft>? openingDraft;
  int get page => location.page;
  set page(int value) => location.page = value;
  bool cloudEnabled = false, syncing = false;
  bool differentVault = false;
  var syncMessage = '', notificationMessage = '';
  String uploadMessage = '';
  double? fileDownloadFraction;
  Map<int, String> get _queries => location.filters;
  // Numeric IP fragments can also look like a private menu code. They may
  // survive a detail round trip, but must never enter the saved filters.
  String? _transientFilter;
  String? get platformId => location.platformId;
  set platformId(String? id) => location.platformId = id;
  String? get editorPlatformId => location.editorPlatformId;
  String? get selectedAccount => location.selectedAccount;
  set selectedAccount(String? id) => location.selectedAccount = id;
  bool get editing => location.editing;
  VaultAccount? editingAccount;
  Timer? refreshTimer, pushTimer, incomingTimer, workerRetry;
  bool workerPaused = false;
  int retrySeconds = 10;
  bool get foreground {
    final state = WidgetsBinding.instance.lifecycleState;
    return !widget.locking &&
        (state == null || state == AppLifecycleState.resumed);
  }

  bool checkingIncoming = false;
  File? prefs;
  DateTime? lastSync;
  String? reconciledEntries;
  late final Future<void> preferencesLoaded;
  Future<void> writingPreferences = Future.value();
  bool canAskNotifications = false, syncAgain = false;
  VaultController get vault => widget.vault;

  @override
  void initState() {
    super.initState();
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      HardwareKeyboard.instance.addHandler(_findKey);
    }
    if (!widget.locking) privacyMenu?.restore(vault.navigationVaultId);
    widget.expiryWidgetLink?.addListener(_queueWidgetLink);
    _queueWidgetLink();
    WidgetsBinding.instance.addObserver(this);
    vault.addListener(_changed);
    if (editing && draftSession.sealed != null) {
      openingDraft = vault.openEditorDraft(draftSession.sealed!);
    } else if (editing && location.editingAccountId != null) {
      editingAccount = vault.accounts
          .where((a) => a.id == location.editingAccountId)
          .firstOrNull;
      if (editingAccount == null) location.editing = false;
    }
    preferencesLoaded = _initialize();
    unawaited(_applyPersonalAiConfig());
    if (!usesLocalBackup) {
      incomingTimer = Timer.periodic(const Duration(seconds: 4), (_) {
        unawaited(_checkIncoming());
      });
    }
    refreshTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
      _autoSync();
    });
  }

  Future<void> _applyPersonalAiConfig() async {
    try {
      if (await vault.applyPersonalAiConfig()) {
        await preferencesLoaded;
        if (mounted && vault.unlocked) _queueSync();
      }
    } on VaultException {
      // A lock or unavailable device key leaves the pending setup for next unlock.
    }
  }

  Future<void> _initialize() async {
    try {
      final file = File('${vault.localDirectory.path}/device-settings.json');
      prefs = file;
      final config = await file.exists()
          ? jsonDecode(await file.readAsString()) as Map
          : {};
      if (!mounted) return;
      setState(() {
        cloudEnabled =
            !usesLocalBackup &&
            !vault.workerEnabled &&
            (widget.openedFromICloud || config['sync'] == true);
        // A timestamp from another service cannot attest to an iCloud Drive upload.
        lastSync =
            !vault.workerEnabled &&
                !widget.openedFromICloud &&
                config['mode'] == 'documents'
            ? DateTime.tryParse(config['lastSync'] as String? ?? '')
            : null;
      });
      if (widget.openedFromICloud ||
          (vault.workerEnabled && config['sync'] == true)) {
        await _writePreferences();
      }
      if (mounted && cloudEnabled) unawaited(_sync());
    } catch (_) {
      /* Local account management also works without device preferences. */
    }
    if (mounted) {
      _changed();
      if (vault.workerEnabled) _autoSync();
    }
  }

  Future<void> _writePreferences() async {
    final file = prefs;
    if (file == null) return;
    final value = jsonEncode({
      'syncPreferenceVersion': 3,
      'sync': cloudEnabled,
      'mode': 'documents',
      'lastSync': lastSync?.toIso8601String(),
    });
    final previous = writingPreferences;
    writingPreferences = () async {
      try {
        await previous;
      } catch (_) {}
      await file.parent.create(recursive: true);
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(value, flush: true);
      await temp.rename(file.path);
    }();
    await writingPreferences;
  }

  void _changed() {
    if (!mounted) return;
    if (!vault.unlocked) {
      _concealPluginMenus();
      return;
    }
    final entries = jsonEncode(VaultReminders.entriesFor(vault.accounts));
    if (entries != reconciledEntries) {
      final firstDeadlines =
          (reconciledEntries == null || reconciledEntries == '[]') &&
          entries != '[]';
      reconciledEntries = entries;
      unawaited(_remind(firstDeadlines));
    }
    setState(() {});
  }

  Future<void> _remind(bool ask) async {
    if (usesLocalBackup) return;
    try {
      final status = await VaultReminders.reconcile(
        vault.accounts,
        requestPermission: ask,
      );
      if (mounted) {
        setState(() {
          canAskNotifications = status == 'notDetermined';
          notificationMessage = status == 'denied' ? '通知已关闭，可在系统设置中开启。' : '';
        });
      }
    } catch (_) {
      if (mounted) setState(() => notificationMessage = '系统通知暂不可用，仍可在到期清单查看。');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The gate conveys actual backgrounding through locking. A UIKit
    // camera can temporarily pause the Flutter view while remaining onscreen.
    if (state == AppLifecycleState.detached) {
      _concealPluginMenus();
    }
    if (state == AppLifecycleState.resumed && mounted && vault.unlocked) {
      if (!widget.locking) privacyMenu?.restore(vault.navigationVaultId);
      _queueWidgetLink();
      setState(() {});
      unawaited(_remind(false));
      _autoSync();
    }
  }

  Future<void> _checkIncoming() async {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    if (!mounted ||
        !vault.unlocked ||
        !cloudEnabled ||
        differentVault ||
        syncing ||
        checkingIncoming) {
      return;
    }
    checkingIncoming = true;
    try {
      final unseen = await vault.hasIncomingDocuments();
      if (unseen &&
          mounted &&
          vault.unlocked &&
          cloudEnabled &&
          !differentVault &&
          !syncing) {
        await _sync();
      }
    } on VaultException {
      // Keep offline edits available. The regular retry and an explicit sync
      // also reconcile the full graph when the provider is available again.
    } finally {
      checkingIncoming = false;
    }
  }

  void _autoSync() {
    if (!mounted || !vault.unlocked || widget.locking) return;
    if (vault.workerEnabled) {
      if (!foreground || workerPaused || workerRetry?.isActive == true) return;
    } else if (!cloudEnabled || differentVault) {
      return;
    }
    unawaited(_sync(poll: true));
  }

  void _resetWorkerRetry() {
    workerRetry?.cancel();
    workerPaused = false;
    retrySeconds = 10;
  }

  Future<void> _configureWorker(WorkerConfig? config) async {
    await preferencesLoaded;
    if (!mounted || !vault.unlocked || widget.locking) return;
    if (cloudEnabled) throw const VaultException('请先关闭 iCloud 同步。');
    if (syncing) throw const VaultException('正在同步，请稍后重试。');
    setState(() {
      syncing = true;
      syncMessage = '';
    });
    try {
      // Persist the provider choice before changing the link, so even a
      // restart after disconnect cannot re-enable an old iCloud preference.
      lastSync = null;
      await _writePreferences();
      if (!mounted || !vault.unlocked || widget.locking) return;
      if (config == null) {
        await vault.disconnectWorker();
      } else {
        await vault.connectWorker(config);
      }
      _resetWorkerRetry();
      pushTimer?.cancel();
    } finally {
      _finishSync();
    }
  }

  void _finishSync() {
    if (!mounted) return;
    setState(() => syncing = false);
    if (syncAgain) {
      syncAgain = false;
      if (vault.unlocked && !widget.locking) _queueSync();
    }
  }

  Future<void> _sync({bool poll = false}) async {
    if (!vault.unlocked || !mounted) return;
    if (vault.workerEnabled ? !foreground : !cloudEnabled) return;
    if (syncing) {
      syncAgain = true;
      return;
    }
    setState(() {
      syncing = true;
      fileDownloadFraction = null;
      syncMessage = '';
    });
    final worker = vault.workerEnabled;
    try {
      if (worker) {
        workerRetry?.cancel();
        await vault.syncWorker(poll: poll);
        _resetWorkerRetry();
        return;
      }
      await _syncDocuments();
      if (!mounted || !vault.unlocked) return;
      setState(() {
        lastSync = DateTime.now();
        syncMessage = '';
        differentVault = false;
      });
      await _writePreferences();
    } catch (e) {
      if (!mounted) return;
      if (worker) {
        if (!vault.unlocked || !vault.workerEnabled) return;
        final code = e is VaultException ? e.code : null;
        if (code == 'worker_cancelled' || widget.locking) return;
        workerPaused = const {
          'worker_auth',
          'foreign_vault',
          'worker_rollback',
        }.contains(code);
        syncMessage = switch (code) {
          'worker_auth' => '设备令牌无效或已撤销，请重新配置连接。',
          'foreign_vault' => '云端保险箱与本机不同，已暂停自动同步。请检查服务地址。',
          'worker_rollback' => '云端版本早于上次同步，已暂停自动同步。请检查服务数据。',
          _ => displayError(e),
        };
        if (!workerPaused) {
          workerRetry = Timer(Duration(seconds: retrySeconds), _autoSync);
          retrySeconds = (retrySeconds * 2).clamp(10, 300);
        }
        return;
      }
      setState(() {
        differentVault = e is VaultException && e.code == 'foreign_vault';
        syncMessage = switch (e) {
          VaultException(code: 'foreign_vault') =>
            '本机和 iCloud 各有一个独立保险箱。你可以继续使用本机保险箱，或切换到 iCloud 里的保险箱。',
          VaultException(code: 'icloud_unconfigured') =>
            '当前版本无法访问 iCloud。请使用已配置秘箱 iCloud 权限的版本后重试。',
          _ => displayError(e),
        };
      });
    } finally {
      _finishSync();
    }
  }

  Future<void> _syncDocuments() async {
    var reading = true, polling = false;
    Future<void> updateProgress() async {
      if (polling) return;
      polling = true;
      try {
        final info = await vault.documentsDownloadStatus();
        if (!reading || !mounted || !vault.unlocked) return;
        final pending = info.total > info.ready;
        setState(() {
          fileDownloadFraction = pending ? info.ready / info.total : null;
          syncMessage = pending
              ? '已就绪 ${info.ready} / ${info.total} 个同步文件，下载后会自动继续。'
              : info.discovering
              ? '正在查找 iCloud 同步文件'
              : '';
        });
      } on VaultException {
        // A temporary progress-query failure need not interrupt the file transfer.
      } finally {
        polling = false;
      }
    }

    final timer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(updateProgress()),
    );
    final wait = Stopwatch()..start();
    try {
      while (mounted && vault.unlocked) {
        try {
          await vault.syncDocuments();
          break;
        } on VaultException catch (e) {
          if (e.code != 'folder_downloading' ||
              wait.elapsed >= const Duration(minutes: 2)) {
            rethrow;
          }
          await updateProgress();
          await Future<void>.delayed(const Duration(seconds: 2));
        }
      }
    } finally {
      reading = false;
      timer.cancel();
    }
    if (!mounted || !vault.unlocked) return;
    final status = await vault.documentsStatus();
    uploadMessage = switch (status.uploaded) {
      true => 'iCloud 已确认上传，其他设备收到文件后会更新',
      false => '已保存，正在等待 iCloud 上传',
      null => '已保存，iCloud 尚未确认上传',
    };
  }

  Future<void> _toggleCloud(bool enabled) async {
    await preferencesLoaded;
    if (!mounted || !vault.unlocked) return;
    if (enabled && vault.workerEnabled) {
      throw const VaultException('请先断开 Cloudflare 同步。');
    }
    setState(() {
      cloudEnabled = enabled;
      syncMessage = '';
      differentVault = false;
    });
    await _writePreferences();
    if (enabled && mounted && vault.unlocked) await _sync();
  }

  Future<void> _useICloudVault() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('切换到 iCloud 里的保险箱？'),
        content: const Text('本机原保险箱会以加密备份保留。下一步请输入 iCloud 保险箱的主密码，解锁成功后才会切换。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('继续'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted && vault.unlocked && differentVault) {
      await vault.stageICloudReplacement();
    }
  }

  void _queueSync() {
    if (!vault.workerEnabled && (!cloudEnabled || differentVault)) return;
    pushTimer?.cancel();
    pushTimer = Timer(const Duration(seconds: 1), _autoSync);
  }

  Future<void> _save(VaultAccount account, VaultAccount? baseline) async {
    await vault.saveAccount(
      account,
      baseline: baseline,
      onConflictCopy: (copy) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('编辑期间，另一台设备更新了此账户。你的修改已存为「${copy.label}」。')),
          );
        }
      },
    );
    if (!mounted || !vault.unlocked) return;
    if (VaultReminders.entriesFor([account]).isNotEmpty) await _remind(true);
    _queueSync();
  }

  void _edit(VaultPlatform platform, [VaultAccount? account]) {
    setState(() {
      draftSession.clear();
      openingDraft = null;
      location.editorPlatformId = platform.id;
      location.editingAccountId = account?.id;
      location.editing = true;
      editingAccount = account;
    });
  }

  void _closeEditor() {
    setState(() {
      draftSession.clear();
      openingDraft = null;
      location.editing = false;
      location.editorPlatformId = location.editingAccountId = null;
      editingAccount = null;
    });
  }

  Future<void> _delete(VaultAccount account) async {
    final linked = vault.accounts.where(
      (a) => a.id != account.id && a.loginAccountId == account.id,
    );
    if (linked.isNotEmpty) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('此账户仍用于其他平台登录'),
          scrollable: true,
          content: Text(
            '请先在以下账户中更换或解除登录关联。\n\n'
            '${linked.map((a) => '${a.platform} · ${accountTitle(a, loginAccount: account)}').join('\n')}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
      return;
    }
    final provider = vault.accounts
        .where((a) => a.id == account.loginAccountId)
        .firstOrNull;
    final title = accountTitle(account, loginAccount: provider);
    final name = account.loginAccountId == null
        ? title
        : '${account.platform} · $title';
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除这个账户？'),
        content: Text(
          '将移除「$name」的登录信息、验证码和 ${account.assets.length} 项资产。'
          '${provider == null ? '' : '不会删除用于登录的 ${provider.platform} 账户。'}'
          '开启同步后，其他设备也会更新。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除账户'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted || !vault.unlocked) return;
    try {
      await vault.deleteAccount(account.id);
      _queueSync();
      if (mounted) _closeAccount();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(displayError(e))));
      }
    }
  }

  bool _findKey(KeyEvent event) {
    final keys = HardwareKeyboard.instance;
    if (event is! KeyDownEvent ||
        !keys.isMetaPressed ||
        keys.isAltPressed ||
        keys.isControlPressed ||
        keys.isShiftPressed ||
        !mounted ||
        !vault.unlocked ||
        widget.locking ||
        ModalRoute.isCurrentOf(context) != true) {
      return false;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyF &&
        primaryLibrary.currentState != null) {
      primaryLibrary.currentState!.focusFilter();
      return true;
    }
    if (event.logicalKey != LogicalKeyboardKey.keyK) return false;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => QuickFind(
        vault: vault,
        onOpen: (account, asset) {
          if (!mounted || !vault.unlocked || widget.locking) return;
          Navigator.of(dialogContext).push<void>(
            MaterialPageRoute(
              builder: (_) => _accountPreview(account.id, assetId: asset?.id),
            ),
          );
        },
      ),
    );
    return true;
  }

  void _view(VaultAccount account, {VaultAsset? asset}) => setState(() {
    location.selectedAsset = asset?.id;
    location.accountHistory.clear();
    selectedAccount = account.id;
  });

  void _openLinkedAccount(VaultAccount account) => setState(() {
    final history = location.accountHistory;
    final previous = history.indexOf(account.id);
    if (previous >= 0) {
      history.removeRange(previous, history.length);
    } else if (selectedAccount != null && selectedAccount != account.id) {
      history.add(selectedAccount!);
    }
    selectedAccount = account.id;
  });

  void _closeAccount() => setState(() {
    location.selectedAsset = null;
    selectedAccount = null;
    while (location.accountHistory.isNotEmpty) {
      final id = location.accountHistory.removeLast();
      if (vault.accounts.any((entry) => entry.id == id)) {
        selectedAccount = id;
        break;
      }
    }
  });

  VaultPlatform? _platform(String? id) =>
      vault.platforms.where((entry) => entry.id == id).firstOrNull;

  Future<void> _managePlatform(VaultPlatform? platform) async {
    final result = await showDialog<Object>(
      context: context,
      builder: (_) => PlatformDialog(vault: vault, platform: platform),
    );
    if (result == null || !mounted || !vault.unlocked) return;
    if (result is VaultPlatform && usesQuickPlatforms) {
      _transientFilter = null;
      _queries.remove(0);
      primaryLibrary.currentState?.clearFilter();
    }
    setState(() => platformId = result is VaultPlatform ? result.id : null);
    _queueSync();
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_findKey);
    qiniuRoute.close();
    aiRoute.close();
    privacyMenu
      ?..removeListener(_menuChanged)
      ..conceal()
      ..dispose();
    widget.expiryWidgetLink?.removeListener(_queueWidgetLink);
    WidgetsBinding.instance.removeObserver(this);
    vault.removeListener(_changed);
    incomingTimer?.cancel();
    refreshTimer?.cancel();
    workerRetry?.cancel();
    pushTimer?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(VaultHome oldWidget) {
    super.didUpdateWidget(oldWidget);
    // iOS can suspend rendering until after both scene notifications arrive.
    final departed = widget.backgroundCount != oldWidget.backgroundCount;
    if (departed || (widget.locking && !oldWidget.locking)) {
      _concealPluginMenus();
      if (vault.workerEnabled) {
        pushTimer?.cancel();
        workerRetry?.cancel();
        syncAgain = false;
      }
    }
    if (!widget.locking && (oldWidget.locking || departed) && vault.unlocked) {
      privacyMenu?.restore(vault.navigationVaultId);
      if (vault.workerEnabled) _queueSync();
    }
    if (oldWidget.expiryWidgetLink != widget.expiryWidgetLink) {
      oldWidget.expiryWidgetLink?.removeListener(_queueWidgetLink);
      widget.expiryWidgetLink?.addListener(_queueWidgetLink);
      _queueWidgetLink();
    }
  }

  bool showingWidgetList = false;
  void _queueWidgetLink() {
    if (widget.expiryWidgetLink?.value != true) return;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(_openWidgetLink()),
    );
    WidgetsBinding.instance.scheduleFrame();
  }

  Future<void> _openWidgetLink() async {
    final link = widget.expiryWidgetLink;
    if (!mounted || !vault.unlocked || link == null || !link.value) return;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    link.value = false;
    if (showingWidgetList) return;
    if (!editing && ModalRoute.of(context)?.isCurrent == true) {
      if (selectedAccount != null) {
        setState(() {
          location.accountHistory.clear();
          selectedAccount = null;
        });
      }
      await _navigate(1);
      return;
    }
    // Keep an unfinished account or modal form underneath the requested list.
    showingWidgetList = true;
    try {
      await Navigator.of(
        context,
      ).push<void>(MaterialPageRoute(builder: _widgetExpiryPreview));
    } finally {
      showingWidgetList = false;
    }
  }

  Widget _widgetExpiryPreview(BuildContext routeContext) => Scaffold(
    appBar: AppBar(leading: const BackButton()),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: vault,
        builder: (_, _) {
          if (!vault.unlocked) return const SizedBox.shrink();
          return VaultLibrary(
            vault: vault,
            expiries: true,
            platform: null,
            onPlatform: (_) {},
            onManagePlatform: (_) {},
            onAddAccount: () {},
            canAskNotifications: canAskNotifications,
            notificationMessage: notificationMessage,
            onEnableNotifications: () => _remind(true),
            onAccount: (a) => Navigator.of(routeContext).push<void>(
              MaterialPageRoute(builder: (_) => _accountPreview(a.id)),
            ),
          );
        },
      ),
    ),
  );

  Widget _accountPreview(String id, {String? assetId}) => ListenableBuilder(
    listenable: vault,
    builder: (_, _) {
      if (!vault.unlocked) return const SizedBox.shrink();
      final account = vault.accounts.where((a) => a.id == id).firstOrNull;
      final platform = _platform(account?.platformId);
      if (account == null || platform == null) {
        return Scaffold(
          appBar: AppBar(),
          body: const Center(child: Text('账户已移除')),
        );
      }
      return AccountDetails(
        vault: vault,
        onChanged: _queueSync,
        maskPasswords: vault.maskPasswords,
        backgroundCount: widget.backgroundCount,
        account: account,
        accounts: vault.accounts,
        onOpenAccount: (other) => Navigator.of(context).push<void>(
          MaterialPageRoute(builder: (_) => _accountPreview(other.id)),
        ),
        platform: platform,
        assetId: assetId,
      );
    },
  );

  Future<void> _navigate(int value) async {
    final returningToPlatforms = value == 0 && platformId != null;
    if (page == value && !returningToPlatforms) return;
    final menuCheck = primaryLibrary.currentState?.pendingMenuCheck;
    if (page == 0 && value == 3 && menuCheck != null) {
      await menuCheck;
      if (!mounted || !vault.unlocked || widget.locking || page != 0) return;
    }
    if (page == 2) {
      try {
        await flushPendingNotes(vault);
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('备忘录尚未保存。${displayError(e)}')));
        }
        return;
      }
      if (!mounted || !vault.unlocked) return;
    }
    setState(() {
      if (!usesQuickPlatforms || page == value) platformId = null;
      page = value;
    });
  }

  Widget _scrollPage(
    String screen,
    Widget Function(ScrollController) builder,
  ) => VaultResumeScroll(
    key: ValueKey(screen),
    initialOffset: location.offsetFor(screen),
    onScroll: (offset) {
      if (vault.unlocked) location.rememberOffset(screen, offset);
    },
    builder: builder,
  );

  Widget _backPage(Widget body, VoidCallback close) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (popped, _) {
      if (!popped && mounted) close();
    },
    child: IosBackSwipe(onBack: close, child: body),
  );

  static const labels = ['我的平台', '到期清单', '备忘录', '设置'];
  static const icons = [
    Icons.grid_view_rounded,
    Icons.event_available_outlined,
    Icons.edit_note_rounded,
    Icons.tune_rounded,
  ];

  Widget _sidebar({required bool compact}) {
    final short = MediaQuery.sizeOf(context).height < 520;
    Widget entry(
      String label,
      IconData icon,
      VoidCallback onTap, {
      bool selected = false,
    }) => Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: ListTile(
        selected: selected,
        selectedColor: leaf,
        selectedTileColor: const Color(0xffd5e5d7),
        contentPadding: compact
            ? const EdgeInsets.symmetric(horizontal: 10)
            : null,
        minLeadingWidth: compact ? 20 : null,
        horizontalTitleGap: compact ? 8 : null,
        minTileHeight: short ? 44 : null,
        leading: Icon(icon, size: 20),
        title: Text(label),
        onTap: onTap,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
    return Material(
      color: const Color(0xffeaf0e9),
      child: Container(
        width: compact ? 148 : 216,
        padding: EdgeInsets.fromLTRB(
          compact ? 8 : 14,
          short ? 16 : 32,
          compact ? 8 : 14,
          short ? 8 : 16,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Row(
              children: [
                VaultMark(size: 35),
                SizedBox(width: 9),
                Text(
                  vaultAppName,
                  style: TextStyle(
                    fontSize: 18,
                    color: ink,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            SizedBox(height: short ? 16 : 38),
            Expanded(
              child: SingleChildScrollView(
                primary: false,
                child: Column(
                  children: [
                    for (int i = 0; i < labels.length; i++)
                      entry(
                        labels[i],
                        icons[i],
                        () => _navigate(i),
                        selected: i == page,
                      ),
                  ],
                ),
              ),
            ),
            const Divider(),
            TextButton.icon(
              onPressed: widget.onLock,
              icon: const Icon(Icons.lock_outline, size: 18),
              label: const Text('锁定保险箱'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final editingPlatform = _platform(editorPlatformId);
    if (editing && editingPlatform != null) {
      Widget editor(VaultEditorDraft? draft) {
        final baseline = draft?.baseline ?? editingAccount;
        return AccountEditor(
          vault: vault,
          maskPasswords: vault.maskPasswords,
          backgroundCount: widget.backgroundCount,
          platform: editingPlatform,
          accounts: vault.accounts,
          account: baseline,
          restored: draft,
          resume: draftSession,
          onSave: (value) => _save(value, baseline),
          onClose: _closeEditor,
        );
      }

      final future = openingDraft;
      final body = future == null
          ? editor(null)
          : FutureBuilder<VaultEditorDraft>(
              future: future,
              builder: (_, snapshot) {
                if (snapshot.hasError) {
                  return Scaffold(
                    appBar: AppBar(
                      leading: BackButton(onPressed: _closeEditor),
                    ),
                    body: const Center(child: Text('无法打开编辑草稿，请返回账户重试。')),
                  );
                }
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                return editor(snapshot.requireData);
              },
            );
      return _backPage(body, _closeEditor);
    }
    if (selectedAccount != null) {
      final a = vault.accounts
          .where((a) => a.id == selectedAccount)
          .firstOrNull;
      final p = _platform(a?.platformId);
      if (a != null && p != null) {
        return _backPage(
          _scrollPage(
            location.selectedAsset == null
                ? 'detail/${a.id}'
                : 'asset/${a.id}/${location.selectedAsset}',
            (scroll) => AccountDetails(
              vault: vault,
              onChanged: _queueSync,
              maskPasswords: vault.maskPasswords,
              backgroundCount: widget.backgroundCount,
              scrollController: scroll,
              assetId: location.selectedAsset,
              platform: p,
              account: a,
              accounts: vault.accounts,
              onOpenAccount: _openLinkedAccount,
              onEdit: () => _edit(p, a),
              onDelete: () => _delete(a),
              onClose: _closeAccount,
            ),
          ),
          _closeAccount,
        );
      }
    }
    if (page == 3 && location.settingsPanel != null) {
      void closePanel() => setState(() => location.settingsPanel = null);
      final content = switch (location.settingsPanel!) {
        SettingsPanel.health => VaultHealthPage(
          vault: vault,
          onChanged: _queueSync,
          onOpenAccount: _view,
          onClose: closePanel,
          initialTab: location.healthTab,
          onTab: (index) => location.healthTab = index,
        ),
        SettingsPanel.devices => DevicesPage(vault: vault, onClose: closePanel),
      };
      return _backPage(content, closePanel);
    }
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 780;
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    // The native Mac window can shrink to 560 points.
    final sidebar = wide || (mac && width >= 560);
    final platform = page == 0 ? _platform(platformId) : null;
    void leavePlatform() => setState(() => platformId = null);
    final main = SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: page == 2 ? double.infinity : 980,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!sidebar)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Row(
                    children: [
                      const VaultMark(size: 27),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          vaultAppName,
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      IconButton(
                        tooltip: '锁定保险箱',
                        onPressed: widget.onLock,
                        icon: const Icon(Icons.lock_outline, size: 20),
                      ),
                    ],
                  ),
                ),
              if (page == 2)
                Expanded(
                  child: VaultNotesPage(
                    vault: vault,
                    onChanged: _queueSync,
                    resumeLocation: location,
                  ),
                )
              else if (page == 0 || page == 1)
                Expanded(
                  child: _scrollPage(
                    'library/$page/${usesQuickPlatforms ? "" : platform?.id ?? ""}',
                    (scroll) => VaultLibrary(
                      key: page == 0 && (usesQuickPlatforms || platform == null)
                          ? primaryLibrary
                          : null,
                      scrollController: scroll,
                      vault: vault,
                      expiries: page == 1,
                      initialJumpPosition: location.jumpPosition,
                      onJumpMoved: (value) => location.jumpPosition = value,
                      initialQuery: usesQuickPlatforms
                          ? (page == 0 ? _transientFilter : null) ??
                                _queries[page] ??
                                ''
                          : '',
                      onQuery: usesQuickPlatforms
                          ? (text) {
                              if (page == 0 &&
                                  privacyMenu?.isPossiblePrefix(text) == true) {
                                _transientFilter = text;
                                _queries.remove(page);
                              } else {
                                if (page == 0) _transientFilter = null;
                                _queries[page] = text;
                              }
                            }
                          : null,
                      privacyMenu:
                          page == 0 && (usesQuickPlatforms || platform == null)
                          ? privacyMenu
                          : null,
                      platform: platform,
                      onPlatform: (p) {
                        if (p == null) {
                          leavePlatform();
                        } else {
                          setState(() => platformId = p.id);
                        }
                      },
                      onManagePlatform: _managePlatform,
                      onAddAccount: () {
                        if (platform != null) _edit(platform);
                      },
                      onAccount: _view,
                      onAsset: (account, asset) => _view(account, asset: asset),
                      canAskNotifications: canAskNotifications,
                      notificationMessage: notificationMessage,
                      onEnableNotifications: () => _remind(true),
                    ),
                  ),
                )
              else
                Expanded(
                  child: _scrollPage(
                    'settings',
                    (scroll) => ListView(
                      controller: scroll,
                      padding: EdgeInsets.fromLTRB(
                        wide ? 38 : 20,
                        wide ? 36 : 18,
                        wide ? 38 : 20,
                        32,
                      ),
                      children: [
                        Text(
                          '设置',
                          style: TextStyle(
                            fontSize: wide ? 33 : 29,
                            fontWeight: FontWeight.w700,
                            color: ink,
                          ),
                        ),
                        const SizedBox(height: 22),
                        VaultSettings(
                          onShowPanel: (panel) =>
                              setState(() => location.settingsPanel = panel),
                          privacyMenu: privacyMenu,
                          qiniuRoute: qiniuRoute,
                          aiRoute: aiRoute,
                          onAiChanged: _queueSync,
                          autoLockEnabled: widget.autoLockEnabled,
                          onToggleAutoLock: widget.onToggleAutoLock,
                          vault: vault,
                          cloudEnabled: cloudEnabled,
                          syncing: syncing,
                          syncMessage: syncMessage,
                          uploadMessage: uploadMessage,
                          fileDownloadFraction: fileDownloadFraction,
                          lastSync: lastSync,
                          onToggleCloud: _toggleCloud,
                          useICloudVault: differentVault
                              ? _useICloudVault
                              : null,
                          onSync: _sync,
                          onConfigureWorker: _configureWorker,
                          onRestore: _queueSync,
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    final scaffold = Scaffold(
      body: Row(
        children: [
          if (sidebar) _sidebar(compact: !wide),
          Expanded(child: main),
        ],
      ),
      bottomNavigationBar: sidebar
          ? null
          : NavigationBar(
              selectedIndex: page,
              onDestinationSelected: _navigate,
              destinations: [
                for (int i = 0; i < labels.length; i++)
                  NavigationDestination(icon: Icon(icons[i]), label: labels[i]),
              ],
            ),
    );
    return IosBackSwipe(
      enabled: platform != null,
      onBack: leavePlatform,
      child: scaffold,
    );
  }
}
