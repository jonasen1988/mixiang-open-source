import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../notes/notes_page.dart';
import '../accounts/account_editor.dart';
import '../accounts/expiry_widget.dart';
import 'vault_resume_location.dart';
import '../vault/vault.dart';
import 'home.dart';
import 'platform_support.dart';
import 'worker_sync_dialog.dart';
import 'expiry_widget_link.dart';
import 'ios_back_swipe.dart';
import 'auto_lock_preference.dart';
import 'cloud_download.dart';
import 'password_character_policy.dart';
import 'style.dart';
import 'password_input_focus.dart';
import 'backup_picker.dart';

class VaultGate extends StatefulWidget {
  const VaultGate({
    super.key,
    required this.vault,
    required this.closeTransientRoutes,
    required this.background,
  });
  final VoidCallback closeTransientRoutes;
  final ValueNotifier<bool> background;
  final VaultController vault;
  @override
  State<VaultGate> createState() => _VaultGateState();
}

class _VaultGateState extends State<VaultGate> with WidgetsBindingObserver {
  final expiryWidgetLink = ExpiryWidgetLink();
  final resumeLocation = VaultResumeLocation();
  final editorResume = AccountEditorResume();
  ExpiryWidgetPublisher? expiryWidget;
  String? resumeVault;
  final password = TextEditingController();
  final confirm = TextEditingController();
  final recovery = TextEditingController();
  final confirmRecovery = TextEditingController();
  bool manualRecovery = false;
  Timer? idle;
  bool _autoLockPreference = true;
  bool _wasPasswordless = false;
  bool get autoLockEnabled => _autoLockPreference && !vault.passwordlessEnabled;
  static const _lifecycle = OptionalMethodChannel('vault/lifecycle');
  bool away = false, nativeInBackground = false;
  int backgroundCount = 0;
  bool usesNativeSceneLifecycle = false;
  bool _requestDeviceUnlock = false, _deviceUnlockScheduled = false;
  bool authenticating = false;
  int foregroundSession = 0, nativeEvents = 0;
  int resumeCount = 0;
  int? interruptedBiometricResume;
  bool openedFromICloud = false;
  bool switchingFromLocal = false;
  bool useSyncedPassword = false;
  WorkerConfig? workerUnlock;
  bool openingWorker = false;
  bool get usingRemotePassword => workerUnlock != null || useSyncedPassword;
  Timer? pickerTimeout;
  Completer<void>? pickerResume;
  bool cloudVaultFound = false;
  Completer<bool>? cloudDownload;
  bool busy = false, recovering = false, obscure = true;
  bool locking = false;
  final rejected = <TextEditingController>{};
  late final passwordFormatter = _formatter(password);
  late final confirmFormatter = _formatter(confirm);
  String? error, recoveryToKeep;
  VaultController get vault => widget.vault;

  PrintablePasswordFormatter _formatter(TextEditingController field) =>
      PrintablePasswordFormatter(
        onRejected: () {
          if (mounted && !rejected.contains(field)) {
            setState(() => rejected.add(field));
          }
        },
        onAccepted: () {
          if (mounted && rejected.contains(field)) {
            setState(() => rejected.remove(field));
          }
        },
      );

  void _clearCredentials() {
    password.clear();
    confirm.clear();
    recovery.clear();
    confirmRecovery.clear();
    rejected.clear();
    useSyncedPassword = false;
    workerUnlock = null;
    obscure = true;
  }

  @override
  void initState() {
    super.initState();
    expiryWidgetLink.start();
    WidgetsBinding.instance.addObserver(this);
    vault.addListener(_refresh);
    if (supportsMobileServices) {
      expiryWidget = ExpiryWidgetPublisher(vault);
    }
    GestureBinding.instance.pointerRouter.addGlobalRoute(_pointer);
    HardwareKeyboard.instance.addHandler(_keyboard);
    _lifecycle.setMethodCallHandler(_nativeLifecycle);
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      unawaited(_observeIOSScene());
    }
    unawaited(
      _run(() async {
        final events = nativeEvents;
        if (defaultTargetPlatform == TargetPlatform.macOS) {
          final background = await _lifecycle.invokeMethod<bool>(
            'isBackground',
          );
          if (background == true && events == nativeEvents && mounted) {
            nativeInBackground = true;
            _background();
          }
        }
        await vault.initialize();
        _autoLockPreference = await loadAutoLockPreference(vault);
        if (vault.unlocked && !away) _touch();
        if (vault.unlocked) await _restoreLocation();
        if (!vault.hasVault) unawaited(_checkForCloudVault());
        if (mounted &&
            !vault.unlocked &&
            (vault.biometricEnabled || vault.canUnlockPasswordless)) {
          _requestDeviceUnlock = true;
        }
      }),
    );
  }

  Future<void> _observeIOSScene() async {
    final events = nativeEvents;
    try {
      final background = await _lifecycle.invokeMethod<bool>(
        'isSceneBackground',
      );
      if (!mounted || background == null) return;
      usesNativeSceneLifecycle = true;
      if (background && events == nativeEvents) {
        nativeInBackground = true;
        _background();
      }
    } on PlatformException {
      // Flutter lifecycle remains available without the native scene bridge.
    }
  }

  Future<bool> _checkForCloudVault() async {
    if (usesLocalBackup) return false;
    try {
      final status = await vault.documentsDownloadStatus().timeout(
        const Duration(seconds: 2),
      );
      if (mounted &&
          !vault.hasVault &&
          !status.discovering &&
          status.total == 0 &&
          cloudVaultFound) {
        setState(() => cloudVaultFound = false);
      }
      if (mounted && !vault.hasVault && status.total > 0 && !cloudVaultFound) {
        setState(() {
          _clearCredentials();
          cloudVaultFound = true;
        });
      }
    } on VaultException {
      // A user can still create a local vault while iCloud is unavailable.
    } on TimeoutException {
      // Cloud metadata can arrive later on a new device.
    }
    return cloudVaultFound;
  }

  void _refresh() {
    if (!mounted) return;
    if (_wasPasswordless != vault.passwordlessEnabled) {
      _wasPasswordless = vault.passwordlessEnabled;
      idle?.cancel();
      if (autoLockEnabled && away && vault.unlocked) {
        unawaited(_lock(automatic: true));
      } else {
        _touch();
      }
    }
    setState(() {});
  }

  Future<void> _run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) setState(() => error = displayError(e));
    } finally {
      if (mounted) {
        setState(() => busy = false);
        _scheduleDeviceUnlock();
      }
    }
  }

  void _pointer(PointerEvent event) {
    if (event is PointerDownEvent ||
        event is PointerSignalEvent ||
        event is PointerMoveEvent) {
      _touch();
    }
  }

  bool _keyboard(KeyEvent event) {
    _touch();
    return false;
  }

  Future<void> _toggleAutoLock(bool enabled) async {
    if (!mounted ||
        !vault.unlocked ||
        vault.passwordlessEnabled ||
        autoLockEnabled == enabled) {
      return;
    }
    setState(() => _autoLockPreference = enabled);
    idle?.cancel();
    if (enabled) _touch();
    try {
      await writeAutoLockPreference(vault, enabled);
    } catch (_) {
      if (mounted) {
        setState(() => _autoLockPreference = !enabled);
        idle?.cancel();
        if (autoLockEnabled && away) {
          unawaited(_lock(automatic: true));
        } else {
          _touch();
        }
      }
      throw const VaultException('未能保存这台设备的自动锁定设置，请重试。');
    }
  }

  void _touch() {
    if (!autoLockEnabled || !vault.unlocked || locking || away) return;
    idle?.cancel();
    idle = Timer(const Duration(minutes: 5), () => _lock(automatic: true));
  }

  Future<void> _lock({bool automatic = false}) async {
    if (!mounted ||
        !vault.unlocked ||
        locking ||
        (automatic && !autoLockEnabled)) {
      return;
    }
    final session = foregroundSession;
    setState(() => locking = true);
    // Flushes and navigation persistence share the controller's work queue.
    // Release any network wait before starting those local operations.
    widget.vault.cancelWorkerRequest();
    idle?.cancel();
    FocusManager.instance.primaryFocus?.unfocus();
    widget.closeTransientRoutes();
    String? lockMessage;
    try {
      await Future.wait([
        editorResume.capture(vault),
        flushPendingNotes(vault),
      ]).timeout(const Duration(seconds: 15));
      if (!automatic && vault.passwordlessEnabled) {
        await vault.pausePasswordless();
      }
    } catch (e) {
      if (!mounted) return;
      if (!automatic && !away && session == foregroundSession) {
        setState(() => locking = false);
        _touch();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('编辑内容尚未保存，请重试。 ${displayError(e)}')),
        );
        return;
      }
      discardPendingNotes(vault);
      lockMessage = '保险箱已自动锁定。最近一次编辑未能确认保存。';
    }
    if (mounted && vault.navigationVaultId != null) {
      try {
        await vault
            .persistNavigation({
              ...resumeLocation.toMap(),
              'filters': resumeLocation.filterSnapshot,
              'sealedEditor': editorResume.sealed,
            })
            .timeout(const Duration(seconds: 3));
      } catch (_) {
        // In-memory restoration remains available if the device cannot write.
      }
    }
    if (!mounted) return;
    setState(() {
      locking = false;
      _clearCredentials();
      openedFromICloud = false;
      recoveryToKeep = null;
      recovering = false;
      error = lockMessage;
    });
    idle?.cancel();
    resumeLocation.filters.clear();
    vault.lock();
    _safeFrame();
    _scheduleDeviceUnlock();
  }

  Future<void> _nativeLifecycle(MethodCall call) async {
    if (!mounted) return;
    nativeEvents++;
    if (call.method == 'background') {
      nativeInBackground = true;
      _background();
    } else if (call.method == 'foreground') {
      nativeInBackground = false;
      _foreground();
    }
  }

  void _background() {
    if (away || !mounted) return;
    widget.background.value = true;
    if (vault.unlocked) relockProtectedNotes(vault);
    final picking =
        isAndroidDevice &&
        (AndroidVaultServices.pickingBackup || isPickingAndroidQr) &&
        !authenticating;
    if (openingWorker || vault.pendingWorkerImport) {
      recovering = false;
      error = null;
      vault.cancelPendingImport();
    } else if (importingBackup && !picking && !vault.hasVault) {
      vault.cancelPendingImport();
    }
    setState(() {
      away = true;
      backgroundCount++;
      if (importingBackup) {
        error = null;
        backupProgress = '';
      }
    });
    // Android SAF opens a separate Activity. Keep the privacy cover in place
    // throughout selection, and bound the exception to automatic locking.
    if (picking) {
      _clearCredentials();
      pickerResume = Completer<void>();
      pickerTimeout = Timer(const Duration(seconds: 30), () {
        if (!mounted || !away) return;
        foregroundSession++;
        _completePicker();
        if (vault.unlocked) {
          unawaited(_lock(automatic: true));
        } else if (importingBackup) {
          vault.cancelPendingImport();
        }
      });
      _safeFrame();
      return;
    }
    if (!autoLockEnabled && vault.unlocked && !authenticating) {
      idle?.cancel();
      _requestDeviceUnlock = false;
      // Commit pending notes and stop recording while retaining the open session.
      unawaited(flushPendingNotes(vault).catchError((Object _) {}));
      _safeFrame();
      return;
    }
    foregroundSession++;
    interruptedBiometricResume = null;
    // A real departure invalidates an ongoing authentication. Its late result
    // must not reopen the vault or prompt again on the same return.
    _requestDeviceUnlock = !authenticating;
    _clearCredentials();
    if (vault.unlocked) {
      unawaited(_lock(automatic: true));
    } else {
      widget.closeTransientRoutes();
      if (authenticating) vault.lock();
    }
    _safeFrame();
  }

  void _completePicker() {
    pickerTimeout?.cancel();
    pickerResume?.complete();
    pickerResume = null;
  }

  void _foreground() {
    if (!mounted) return;
    if (away) {
      expiryWidget?.resume();
      setState(() => away = false);
      _completePicker();
      widget.background.value = false;
    }
    _safeFrame();
    _scheduleDeviceUnlock();
  }

  void _safeFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && (away || locking || !vault.unlocked || !autoLockEnabled)) {
        unawaited(_lifecycle.invokeMethod<void>('privacyReady'));
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _scheduleDeviceUnlock() {
    if (!mounted ||
        away ||
        locking ||
        busy ||
        authenticating ||
        !_requestDeviceUnlock ||
        _deviceUnlockScheduled ||
        vault.unlocked) {
      return;
    }
    _deviceUnlockScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _deviceUnlockScheduled = false;
      if (!mounted ||
          away ||
          locking ||
          busy ||
          authenticating ||
          !_requestDeviceUnlock) {
        return;
      }
      if (defaultTargetPlatform == TargetPlatform.iOS &&
          (WidgetsBinding.instance.lifecycleState !=
                  AppLifecycleState.resumed ||
              interruptedBiometricResume == resumeCount)) {
        return;
      }
      _requestDeviceUnlock = false;
      if (vault.hasVault &&
          !vault.unlocked &&
          !vault.pendingImport &&
          !recovering &&
          !usingRemotePassword &&
          cloudDownload == null) {
        if (vault.canUnlockPasswordless) {
          unawaited(
            _authenticate(() async {
              await vault.unlockPasswordless();
              _clearCredentials();
            }),
          );
        } else if (vault.biometricEnabled) {
          unawaited(_unlockBiometric(automatic: true));
        }
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  Future<void> _restoreLocation() async {
    final id = vault.navigationVaultId;
    if (id == null) return;
    final alreadyOpen = resumeVault == id;
    if (!alreadyOpen) {
      resumeLocation.clear();
      editorResume.clear();
      resumeVault = id;
    }
    try {
      final saved = await vault.consumeNavigation();
      if (saved == null || !mounted || vault.navigationVaultId != id) {
        return;
      }
      if (!alreadyOpen) {
        resumeLocation.restore(saved);
        editorResume.sealed = saved['sealedEditor'] as String?;
      }
      resumeLocation.restoreFilters(saved['filters']);
    } on VaultException {
      // A damaged device-local navigation file must not prevent vault access.
    }
  }

  Future<void> _authenticate(Future<void> Function() action) => _run(() async {
    _requestDeviceUnlock = false;
    authenticating = true;
    final session = foregroundSession;
    try {
      await action();
      if (session == foregroundSession && vault.unlocked) {
        await _restoreLocation();
      }
    } finally {
      authenticating = false;
      if (session != foregroundSession) {
        if (vault.unlocked) vault.lock();
        _clearCredentials();
        recoveryToKeep = null;
      }
    }
  });

  Future<void> _unlockBiometric({
    bool automatic = false,
  }) => _authenticate(() async {
    final session = foregroundSession;
    final startedOnResume = resumeCount;
    try {
      await vault.unlockBiometric();
    } on VaultException catch (e) {
      // Only an OS interruption may re-arm an automatic request, once and
      // on a later activation. A user cancellation stays on the password form.
      if (automatic &&
          defaultTargetPlatform == TargetPlatform.iOS &&
          e.code == 'biometric_interrupted' &&
          session == foregroundSession &&
          interruptedBiometricResume == null) {
        interruptedBiometricResume = startedOnResume;
        _requestDeviceUnlock = true;
      }
      rethrow;
    }
    _clearCredentials();
    _touch();
  });

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      // iOS also reports these Flutter states when a full-screen camera
      // covers the Flutter view. The UIWindowScene still owns the session.
      if (!usesNativeSceneLifecycle) _background();
    } else if (state == AppLifecycleState.resumed && !nativeInBackground) {
      resumeCount++;
      if (!away) expiryWidget?.refresh();
      if (supportsMobileServices && vault.initialized) {
        // The iOS provider preference can change while Settings is in front.
        unawaited(vault.refreshAutoFill().catchError((Object _) {}));
      }
      _foreground();
    }
  }

  @override
  void dispose() {
    _completePicker();
    expiryWidgetLink.dispose();
    idle?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _lifecycle.setMethodCallHandler(null);
    expiryWidget?.dispose();
    vault.removeListener(_refresh);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_pointer);
    HardwareKeyboard.instance.removeHandler(_keyboard);
    password.dispose();
    confirm.dispose();
    recovery.dispose();
    confirmRecovery.dispose();
    super.dispose();
  }

  Future<void> _submit() => _authenticate(() async {
    if (recovering || !vault.hasVault) {
      if (password.text.isEmpty) {
        throw const FormatException('请输入主密码。');
      }
      if (password.text != confirm.text) {
        throw const FormatException('两次输入的主密码不一致。');
      }
      if (recovering) {
        await vault.recover(recovery.text.trim(), password.text);
      } else {
        final session = foregroundSession;
        final found = await _checkForCloudVault();
        if (!mounted || away || session != foregroundSession) return;
        if (found) {
          await _openSynced();
          return;
        }
        final supplied = manualRecovery ? recovery.text.trim() : null;
        if (supplied != null) {
          if (supplied.isEmpty) throw const FormatException('请输入恢复密钥。');
          if (supplied != confirmRecovery.text.trim()) {
            throw const FormatException('两次输入的恢复密钥不一致。');
          }
        }
        recoveryToKeep = await vault.setup(
          password.text,
          recoveryCode: supplied,
        );
      }
    } else {
      final switching =
          vault.hasStagedReplacement && !vault.pendingWorkerImport;
      final worker = workerUnlock;
      if (worker != null) {
        await vault.unlockWithWorkerPassword(password.text, worker);
      } else if (useSyncedPassword) {
        await vault.unlockWithDocumentsPassword(password.text);
      } else {
        await vault.unlock(password.text);
      }
      if (switching) openedFromICloud = true;
    }
    _clearCredentials();
    recovering = false;
    _touch();
  });

  Future<void> _openSynced() async {
    _clearCredentials();
    final result = Completer<bool>();
    setState(() {
      switchingFromLocal = vault.hasVault;
      cloudDownload = result;
    });
    try {
      if (await result.future) openedFromICloud = true;
    } on VaultException catch (e) {
      if (e.code != 'same_vault' || !vault.canUnlockWithDocumentsPassword) {
        rethrow;
      }
      setState(() => useSyncedPassword = true);
    }
  }

  Future<void> _openWorker() async {
    final session = foregroundSession;
    bool current() => mounted && !away && session == foregroundSession;
    _clearCredentials();
    final config = await requestWorkerConnection(
      context,
      vault,
      vault.hasVault ? WorkerAction.unlock : WorkerAction.open,
    );
    if (config == null || !current()) return;
    if (vault.hasVault) {
      if (vault.canUnlockWithWorkerPassword) {
        setState(() => workerUnlock = config);
      }
      return;
    }
    openingWorker = true;
    setState(() => backupProgress = '正在读取 Cloudflare 保险箱…');
    try {
      await vault.bootstrapFromWorker(config);
      if (!current()) vault.cancelPendingImport();
    } catch (_) {
      if (current()) rethrow;
    } finally {
      openingWorker = false;
      if (mounted) setState(() => backupProgress = '');
    }
  }

  Widget _workerButton() => TextButton.icon(
    key: const ValueKey('worker-open'),
    onPressed: busy ? null : () => _run(_openWorker),
    icon: const Icon(Icons.cloud_sync_outlined),
    label: Text(
      vault.hasVault ? '使用 Cloudflare 最新主密码' : '打开已有的 Cloudflare 保险箱',
    ),
  );

  Widget _qiniuRestoreButton() => TextButton(
    onPressed: busy
        ? null
        : () => _run(() => _restoreFromBackup(BackupLocation.qiniu)),
    child: const Text('从七牛云备份恢复'),
  );

  bool importingBackup = false;
  String backupProgress = '';
  Future<void> _restoreFromBackup([
    BackupLocation location = BackupLocation.iCloud,
  ]) async {
    final session = foregroundSession;
    bool current() => mounted && !away && session == foregroundSession;
    if (!current()) return;
    if (!vault.hasVault && manualRecovery) _clearCredentials();
    importingBackup =
        location == BackupLocation.qiniu || location == BackupLocation.file;
    void progress(String status) {
      if (current()) setState(() => backupProgress = status);
    }

    try {
      final id = await chooseVaultBackup(
        context,
        vault,
        location: location,
        active: () =>
            current() ||
            (mounted &&
                location == BackupLocation.file &&
                pickerResume != null &&
                session == foregroundSession),
        progress: progress,
      );
      final resume = pickerResume;
      if (resume != null) await resume.future;
      if (id == null || !current()) return;
      _clearCredentials();
      progress('正在读取加密备份…');
      await vault.bootstrapFromBackup(id);
    } catch (_) {
      if (current()) rethrow;
    } finally {
      if (importingBackup && !vault.hasVault) vault.cancelPendingImport();
      importingBackup = false;
      if (mounted) setState(() => backupProgress = '');
    }
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      Offstage(
        offstage: away || locking,
        child: TickerMode(
          enabled: !away && !locking,
          child: _contents(context),
        ),
      ),
      if (away || locking)
        const Scaffold(body: Center(child: Icon(Icons.lock_outline))),
    ],
  );

  void _leaveImportedVault() {
    setState(() {
      _clearCredentials();
      openedFromICloud = false;
      recovering = false;
      error = null;
    });
    vault.cancelPendingImport();
  }

  void _toggleRecovery() {
    setState(() {
      _clearCredentials();
      recovering = !recovering;
      error = null;
    });
  }

  Widget _recoveryField(
    TextEditingController controller,
    String label, {
    bool last = false,
  }) => PasswordInputFocus(
    child: TextField(
      controller: controller,
      enabled: !busy,
      keyboardType: TextInputType.visiblePassword,
      smartDashesType: SmartDashesType.disabled,
      smartQuotesType: SmartQuotesType.disabled,
      enableIMEPersonalizedLearning: false,
      obscureText: true,
      autocorrect: false,
      enableSuggestions: false,
      textInputAction: last ? TextInputAction.done : TextInputAction.next,
      onSubmitted: last ? (_) => _submit() : null,
      decoration: InputDecoration(labelText: label),
    ),
  );

  void _chooseRecovery(bool manual) {
    if (manualRecovery == manual) return;
    setState(() {
      manualRecovery = manual;
      recovery.clear();
      confirmRecovery.clear();
      error = null;
    });
  }

  Widget _contents(BuildContext context) {
    final download = cloudDownload;
    if (download != null) {
      return CloudDownload(
        vault: vault,
        replacing: switchingFromLocal,
        onFinished: (opened, error) {
          setState(() {
            cloudDownload = null;
            if (error is VaultException &&
                error.code == 'cloud_vault_not_found') {
              cloudVaultFound = false;
            }
          });
          if (error == null) {
            download.complete(opened);
          } else {
            download.completeError(error);
          }
        },
      );
    }
    final code = recoveryToKeep;
    if (vault.unlocked && code == null && !busy) {
      final id = vault.navigationVaultId;
      if (id != resumeVault) {
        resumeLocation.clear();
        editorResume.clear();
        resumeVault = id;
      }
      return VaultHome(
        locking: away || locking,
        backgroundCount: backgroundCount,
        expiryWidgetLink: away || locking ? null : expiryWidgetLink,
        key: ValueKey(id),
        resumeLocation: resumeLocation,
        editorResume: editorResume,
        vault: vault,
        autoLockEnabled: autoLockEnabled,
        onToggleAutoLock: _toggleAutoLock,
        onLock: () => _lock(),
        openedFromICloud: openedFromICloud,
      );
    }
    if (!vault.initialized && error == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final setup = !vault.hasVault;
    Widget field(
      TextEditingController controller,
      String title, {
      bool last = false,
    }) {
      final input = TextField(
        controller: controller,
        keyboardType: TextInputType.visiblePassword,
        inputFormatters: [
          controller == password ? passwordFormatter : confirmFormatter,
        ],
        smartDashesType: SmartDashesType.disabled,
        smartQuotesType: SmartQuotesType.disabled,
        enableIMEPersonalizedLearning: false,
        obscureText: obscure,
        autocorrect: false,
        enableSuggestions: false,
        textInputAction: last ? TextInputAction.done : TextInputAction.next,
        onSubmitted: last
            ? (_) {
                if (!busy) _submit();
              }
            : null,
        decoration: InputDecoration(
          labelText: title,
          errorText: rejected.contains(controller)
              ? '本次输入未采用。请用英文、数字、半角符号或空格。'
              : null,
          errorMaxLines: 2,
          helperText: controller == password ? '支持英文、数字、半角符号和空格' : null,
          suffixIcon: controller == password
              ? IconButton(
                  tooltip: obscure ? '显示主密码' : '隐藏主密码',
                  icon: Icon(
                    obscure
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                  onPressed: () => setState(() => obscure = !obscure),
                )
              : null,
        ),
      );
      return PasswordInputFocus(child: input);
    }

    final form = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (backupProgress.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(backupProgress, style: const TextStyle(color: leaf)),
          ),

        if (code != null) ...[
          const Text(
            '保存恢复密钥',
            style: TextStyle(fontSize: 27, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 10),
          const Text(
            '请把这串密钥抄写并保存在安全的地方。忘记主密码时，可以用它恢复保险箱。',
            style: TextStyle(color: slate, height: 1.6),
          ),
          const SizedBox(height: 20),
          DecoratedBox(
            decoration: BoxDecoration(
              color: const Color(0xffe7efe7),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: SelectableText(
                code,
                style: const TextStyle(fontSize: 18, fontFamily: 'monospace'),
              ),
            ),
          ),
          const SizedBox(height: 20),
          FilledButton(
            onPressed: () {
              setState(() => recoveryToKeep = null);
              _touch();
            },
            child: const Text('我已保存，打开保险箱'),
          ),
        ] else if (!vault.initialized) ...[
          Text(error ?? '无法打开保险箱'),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: () => _run(vault.initialize),
            child: const Text('重新打开'),
          ),
        ] else if (setup && cloudVaultFound) ...[
          const Text(
            'iCloud 中已有保险箱',
            style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          const Text('在这台设备打开同一份数据，然后输入原设备的主密码。'),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: busy ? null : () => _run(_openSynced),
            icon: const Icon(Icons.cloud_download_outlined),
            label: const Text('打开已有的 iCloud 保险箱'),
          ),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(error!),
            ),
          TextButton(
            onPressed: busy ? null : () => _run(_restoreFromBackup),
            child: const Text('从历史备份恢复'),
          ),
          _qiniuRestoreButton(),
          _workerButton(),
        ] else ...[
          Text(
            recovering
                ? '重设主密码'
                : setup
                ? '创建个人保险箱'
                : vault.pendingWorkerImport || workerUnlock != null
                ? '解锁 Cloudflare 保险箱'
                : vault.hasStagedReplacement || useSyncedPassword
                ? '解锁 iCloud 保险箱'
                : '解锁保险箱',
            style: const TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w700,
              color: ink,
            ),
          ),
          const SizedBox(height: 9),
          Text(
            recovering
                ? '输入创建保险箱时保存的恢复密钥。'
                : setup
                ? '用一个主密码，加密保存你的账户和验证码。'
                : vault.hasStagedReplacement
                ? '请输入创建云端保险箱时设置的主密码。解锁成功后，本机原有保险箱会以加密副本保留。'
                : usingRemotePassword || vault.pendingWorkerImport
                ? '请输入这个保险箱当前的主密码。'
                : '输入主密码，查看已保存的账户。',
            style: const TextStyle(fontSize: 15, height: 1.55, color: slate),
          ),
          const SizedBox(height: 24),
          if (recovering) ...[
            _recoveryField(recovery, '恢复密钥'),
            const SizedBox(height: 12),
          ],
          field(
            password,
            recovering ? '新主密码' : '主密码',
            last: !setup && !recovering,
          ),
          if (setup || recovering) ...[
            const SizedBox(height: 12),
            field(confirm, '确认主密码', last: !setup || !manualRecovery),
          ],
          if (setup && !recovering) ...[
            const SizedBox(height: 16),
            const Text('恢复密钥', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              children: [
                for (final manual in [false, true])
                  ChoiceChip(
                    label: Text(manual ? '手动输入' : '系统生成'),
                    selected: manualRecovery == manual,
                    onSelected: busy ? null : (_) => _chooseRecovery(manual),
                  ),
              ],
            ),
            if (manualRecovery) ...[
              const SizedBox(height: 6),
              const Text(
                '请输入由安全随机工具生成的 43 位 Base64URL 密钥。请勿使用普通密码或重复使用其他保险箱的密钥。',
                style: TextStyle(color: slate, height: 1.5),
              ),
              const SizedBox(height: 12),
              _recoveryField(recovery, '输入恢复密钥'),
              const SizedBox(height: 12),
              _recoveryField(confirmRecovery, '确认恢复密钥', last: true),
            ],
          ],
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: busy ? null : _submit,
            icon: busy
                ? const SizedBox.square(
                    dimension: 17,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.lock_open_rounded, size: 18),
            label: Text(
              recovering
                  ? '恢复并解锁'
                  : setup
                  ? '创建保险箱'
                  : '解锁',
            ),
          ),
          const SizedBox(height: 10),
          if (setup ||
              (!recovering &&
                  !usingRemotePassword &&
                  vault.canUnlockWithWorkerPassword))
            _workerButton(),
          if (setup && !usesLocalBackup) ...[
            TextButton.icon(
              onPressed: busy ? null : () => _run(_openSynced),
              icon: const Icon(Icons.cloud_download_outlined),
              label: const Text('打开已有的 iCloud 保险箱'),
            ),
            TextButton(
              onPressed: busy ? null : () => _run(_restoreFromBackup),
              child: const Text('从历史备份恢复'),
            ),
            _qiniuRestoreButton(),
          ] else if (setup) ...[
            TextButton(
              onPressed: busy
                  ? null
                  : () => _run(() => _restoreFromBackup(BackupLocation.file)),
              child: const Text('从加密备份文件恢复'),
            ),
            if (isAndroidDevice) _qiniuRestoreButton(),
          ] else ...[
            if (!usesLocalBackup &&
                !vault.workerEnabled &&
                !recovering &&
                !vault.pendingImport &&
                !usingRemotePassword)
              TextButton.icon(
                onPressed: busy ? null : () => _run(_openSynced),
                icon: const Icon(Icons.cloud_download_outlined),
                label: const Text('打开已有的 iCloud 保险箱'),
              ),
            if (vault.pendingImport || usingRemotePassword)
              TextButton(
                onPressed: busy ? null : _leaveImportedVault,
                child: Text(
                  vault.hasStagedReplacement || usingRemotePassword
                      ? '返回本机保险箱'
                      : '返回',
                ),
              ),
            if (!recovering && vault.biometricEnabled)
              TextButton.icon(
                onPressed: busy ? null : _unlockBiometric,
                icon: const Icon(Icons.fingerprint),
                label: const Text('使用生物识别解锁'),
              ),
            if (!vault.hasStagedReplacement)
              TextButton(
                onPressed: busy ? null : _toggleRecovery,
                child: Text(recovering ? '返回主密码解锁' : '使用恢复密钥'),
              ),
          ],
        ],
      ],
    );
    final canGoBack =
        !busy &&
        code == null &&
        (recovering || vault.pendingImport || usingRemotePassword);
    return IosBackSwipe(
      enabled: canGoBack,
      onBack: recovering ? _toggleRecovery : _leaveImportedVault,
      child: Scaffold(
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 760;
              final panel = Container(
                padding: EdgeInsets.all(wide ? 38 : 22),
                decoration: BoxDecoration(
                  color: const Color(0xff183b31),
                  borderRadius: BorderRadius.circular(22),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Row(
                      children: [
                        Icon(
                          Icons.lock_outline_rounded,
                          color: Color(0xffb8d8be),
                          size: 21,
                        ),
                        SizedBox(width: 10),
                        Text(
                          vaultAppName,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 20,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    if (wide)
                      const Expanded(
                        child: Center(
                          child: SizedBox.square(
                            dimension: 170,
                            child: CustomPaint(painter: DialPainter()),
                          ),
                        ),
                      ),
                  ],
                ),
              );
              if (!wide) {
                return Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(24),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 420),
                      child: Column(
                        children: [panel, const SizedBox(height: 34), form],
                      ),
                    ),
                  ),
                );
              }
              return Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(28),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 920),
                    child: IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            flex: 9,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 430),
                              child: panel,
                            ),
                          ),
                          const SizedBox(width: 48),
                          Expanded(flex: 11, child: Center(child: form)),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class DialPainter extends CustomPainter {
  const DialPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final r = size.shortestSide / 2 - 6;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final scale in [1.0, .91, .62]) {
      canvas.drawCircle(
        center,
        r * scale,
        paint..color = const Color(0xff729b84),
      );
    }
    for (int i = 0; i < 48; i++) {
      final a = math.pi * 2 * i / 48;
      final unit = Offset(math.cos(a), math.sin(a));
      canvas.drawLine(
        center + unit * r * (i % 4 == 0 ? .72 : .81),
        center + unit * r * .86,
        paint
          ..color = i % 4 == 0
              ? const Color(0xffd6ebd1)
              : const Color(0xff719483)
          ..strokeWidth = i % 4 == 0 ? 2 : 1,
      );
    }
    canvas.drawCircle(
      center,
      r * .43,
      paint
        ..style = PaintingStyle.fill
        ..color = const Color(0xff305546),
    );
    canvas.drawLine(
      center,
      center + Offset(r * .21, -r * .22),
      paint
        ..style = PaintingStyle.stroke
        ..color = const Color(0xffd6ebd1)
        ..strokeWidth = 5
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(DialPainter oldDelegate) => false;
}
