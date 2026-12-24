import 'dart:async';
import 'package:flutter/material.dart';
import '../ui/platform_support.dart';
import 'package:flutter/services.dart';

import '../ui/password_character_policy.dart';
import '../ui/password_input_focus.dart';
import '../vault/password_policy.dart';
import '../vault/vault.dart';
import 'account_password_visibility.dart';
import 'asset_fields.dart';
import 'expiry_input.dart';
import 'login_account_picker.dart';
import 'reminders.dart';
import 'totp.dart';

// The system document picker temporarily covers the Flutter activity.
// The camera preview instead stays inside our secure window.
Object? _androidQrPicker;
bool get isPickingAndroidQr => _androidQrPicker != null;

/// Keeps only authenticated ciphertext across a lock. The live reader belongs
/// to the visible editor and is detached when that editor is disposed.
class AccountEditorResume {
  String? sealed;
  VaultEditorDraft Function()? read;

  Future<void> capture(VaultController vault) async {
    final current = read;
    if (current != null) {
      final value = await vault.sealEditorDraft(current());
      if (identical(current, read)) sealed = value;
    }
  }

  void clear() {
    read = null;
    sealed = null;
  }
}

class AccountEditor extends StatefulWidget {
  const AccountEditor({
    super.key,
    this.account,
    this.accounts = const [],
    this.vault,
    this.maskPasswords = true,
    this.backgroundCount = 0,
    this.restored,
    this.resume,
    required this.platform,
    required this.onSave,
    this.onClose,
  });

  final VaultAccount? account;
  final List<VaultAccount> accounts;
  final VaultController? vault;
  final bool maskPasswords;
  final int backgroundCount;
  final VaultEditorDraft? restored;
  final AccountEditorResume? resume;
  final VaultPlatform platform;
  final Future<void> Function(VaultAccount account) onSave;
  final VoidCallback? onClose;

  @override
  State<AccountEditor> createState() => _AccountEditorState();
}

class _AccountEditorState extends State<AccountEditor>
    with WidgetsBindingObserver, AccountPasswordVisibility<AccountEditor> {
  final _form = GlobalKey<FormState>();
  VaultAccount? get _initial => widget.restored?.account ?? widget.account;
  late final _scroll = ScrollController(
    initialScrollOffset:
        (widget.restored?.form['offset'] as num?)?.toDouble() ?? 0,
  );
  late final VaultEditorDraft Function() _capture = _snapshot;
  late final _accountId = _initial?.id ?? VaultAccount.newId();
  late final _assets = [
    for (final a in _initial?.assets ?? const <VaultAsset>[])
      AssetDraft.fromAsset(a)
        ..expanded =
            (widget.restored?.form['expanded'] as List?)?.contains(a.id) ??
            false,
  ];
  late final _label = TextEditingController(text: _initial?.label);
  late final _username = TextEditingController(text: _initial?.username);
  late String? _loginAccountId = _initial?.loginAccountId;
  late final _password = TextEditingController(text: _initial?.password);
  late final _passwordFormatter = PrintablePasswordFormatter(
    onRejected: () {
      if (!_passwordRejected) setState(() => _passwordRejected = true);
    },
    onAccepted: () {
      if (_passwordRejected) setState(() => _passwordRejected = false);
    },
  );
  late final _website = TextEditingController(text: _initial?.website);
  late final _notes = TextEditingController(text: _initial?.notes);
  late final _expiryLabel = TextEditingController(
    text: _initial?.expiryLabel ?? '账户',
  );
  late final _totpInput = TextEditingController(
    text: widget.restored?.form['totpInput'] as String?,
  );
  late String? _totpUri = _initial?.otpauthUri;
  late DateTime? _expiry = _initial?.expiresAt;
  late bool _dateOnly = _initial?.expiryDateOnly ?? true;
  bool _passwordRejected = false;
  late bool _addingTotp = widget.restored?.form['addingTotp'] == true;
  bool _readingQr = false;
  bool _busy = false;
  String? _totpError;
  String? _saveError;

  @override
  void initState() {
    super.initState();
    widget.resume?.read = _capture;
  }

  @override
  void didUpdateWidget(AccountEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.backgroundCount != widget.backgroundCount ||
        oldWidget.maskPasswords != widget.maskPasswords ||
        oldWidget.account?.id != widget.account?.id) {
      resetPasswordVisibility();
    }
  }

  VaultAccount _value({required bool trim}) => VaultAccount(
    id: _accountId,
    platform: widget.platform.name,
    platformId: widget.platform.id,
    assets: [for (final a in _assets) a.toAsset(trim: trim)],
    label: trim ? _label.text.trim() : _label.text,
    username: trim ? _username.text.trim() : _username.text,
    loginAccountId: _loginAccountId,
    password: _password.text,
    website: trim ? _website.text.trim() : _website.text,
    notes: _notes.text,
    otpauthUri: _totpUri,
    expiresAt: _expiry,
    expiryDateOnly: _dateOnly,
    expiryLabel: trim && _expiryLabel.text.trim().isEmpty
        ? '账户'
        : _expiryLabel.text,
  );

  VaultEditorDraft _snapshot() => (
    account: _value(trim: false),
    baseline: widget.account,
    form: <String, dynamic>{
      'expanded': [
        for (final a in _assets)
          if (a.expanded) a.id,
      ],
      'offset': _scroll.hasClients ? _scroll.offset : 0.0,
      'addingTotp': _addingTotp,
      'totpInput': _totpInput.text,
    },
  );

  @override
  void dispose() {
    if (identical(widget.resume?.read, _capture)) widget.resume?.read = null;
    if (isAndroidDevice && _readingQr) {
      unawaited(
        accountChannel
            .invokeMethod<void>('readQr', 'cancel')
            .catchError((Object _) {}),
      );
    }
    _scroll.dispose();
    for (final controller in [
      _label,
      _username,
      _password,
      _website,
      _notes,
      _expiryLabel,
      _totpInput,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || _readingQr) return;
    final invalidFields = _form.currentState!.validateGranularly();
    if (invalidFields.isNotEmpty) {
      await Scrollable.ensureVisible(
        invalidFields.first.context,
        alignment: 0.3,
      );
      return;
    }
    if (_addingTotp && !_bindTotp()) return;
    // Detach the text input client while this route and its semantics still exist.
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _busy = true;
      _saveError = null;
    });
    try {
      final account = _value(trim: true);
      await widget.onSave(account);
      if (mounted) {
        final close = widget.onClose;
        if (close == null) {
          if (ModalRoute.of(context)?.isCurrent == true) {
            Navigator.of(context).pop(true);
          }
        } else {
          close();
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _saveError = e.toString();
        });
      }
    }
  }

  bool _bindTotp([String? scanned]) {
    try {
      final login = _username.text.trim().isEmpty
          ? _label.text.trim()
          : _username.text.trim();
      final credential = TotpCredential.parse(
        scanned ?? _totpInput.text,
        label: login.isEmpty
            ? widget.platform.name
            : '${widget.platform.name}:$login',
      );
      setState(() {
        _totpUri = credential.uri;
        _totpInput.clear();
        _totpError = null;
        _addingTotp = false;
      });
      return true;
    } on FormatException catch (e) {
      setState(
        () => _totpError = scanned == null ? e.message : '图片中没有有效的 TOTP 设置密钥。',
      );
      return false;
    }
  }

  Future<void> _scan(String source) async {
    if (_readingQr || isPickingAndroidQr) return;
    final generation = widget.vault?.sessionGeneration;
    final picker = Object();
    if (isAndroidDevice && source == 'file') _androidQrPicker = picker;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _readingQr = true;
      _totpError = null;
    });
    try {
      final value = await accountChannel.invokeMethod<String>('readQr', source);
      if (!mounted ||
          value == null ||
          widget.vault?.unlocked == false ||
          widget.vault?.sessionGeneration != generation) {
        return;
      }
      // Parse scanned secrets directly. They must never pass through an IME
      // client, even when the scanned credential is invalid.
      _bindTotp(value);
    } on PlatformException catch (e) {
      if (mounted) setState(() => _totpError = e.message ?? '读取二维码失败');
    } on MissingPluginException {
      if (mounted) setState(() => _totpError = '当前设备无法读取二维码，请输入设置密钥');
    } finally {
      if (identical(_androidQrPicker, picker)) _androidQrPicker = null;
      if (mounted) setState(() => _readingQr = false);
    }
  }

  Widget _field(
    String label,
    TextEditingController controller, {
    TextInputType? type,
    Key? key,
    int lines = 1,
    bool secret = false,
  }) {
    final field = TextFormField(
      key: key,
      controller: controller,
      keyboardType: type,
      obscureText: secret && widget.maskPasswords && !passwordRevealed,
      obscuringCharacter: '*',
      inputFormatters: secret ? [_passwordFormatter] : null,
      smartDashesType: secret ? SmartDashesType.disabled : null,
      smartQuotesType: secret ? SmartQuotesType.disabled : null,
      enableIMEPersonalizedLearning: !secret,
      autocorrect: false,
      enableSuggestions: false,
      maxLines: lines,
      minLines: lines,
      textInputAction: lines > 1
          ? TextInputAction.newline
          : TextInputAction.next,

      decoration: InputDecoration(
        labelText: label,
        suffixIcon: secret && widget.maskPasswords ? passwordEye : null,
        helperText: !secret
            ? null
            : isPrintablePassword(widget.account?.password ?? '')
            ? printablePasswordHint
            : '可保留原密码。如需更换，请全选后输入半角英文字母、数字、符号或空格，也可清空。',
        helperMaxLines: 3,
        errorText: secret && _passwordRejected
            ? '这次输入未采用。$printablePasswordHint'
            : null,
        errorMaxLines: 3,
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: secret ? PasswordInputFocus(child: field) : field,
    );
  }

  Widget _section(String title, List<Widget> children) => Container(
    margin: const EdgeInsets.only(bottom: 18),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: const Color(0xFFDFE5DE)),
    ),
    padding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Text(
            title,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 17),
          ),
        ),
        ...children,
      ],
    ),
  );

  Widget _totpSection() => _section('双重验证', [
    if (_addingTotp) ...[
      PasswordInputFocus(
        child: TextField(
          controller: _totpInput,
          smartDashesType: SmartDashesType.disabled,
          smartQuotesType: SmartQuotesType.disabled,
          enableIMEPersonalizedLearning: false,
          enabled: !_readingQr,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.visiblePassword,
          decoration: InputDecoration(
            labelText: '设置密钥或 otpauth 链接',
            errorText: _totpError,
            errorMaxLines: 4,
          ),
          onSubmitted: (_) => _bindTotp(),
        ),
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        children: [
          if (supportsMobileServices)
            TextButton.icon(
              onPressed: _readingQr ? null : () => _scan('camera'),
              icon: const Icon(Icons.camera_alt_outlined),
              label: const Text('拍摄二维码'),
            ),
          if (!isWindowsDesktop)
            TextButton.icon(
              onPressed: _readingQr ? null : () => _scan('file'),
              icon: const Icon(Icons.image_outlined),
              label: const Text('从图片导入'),
            ),
          TextButton(
            onPressed: _readingQr ? null : _bindTotp,
            child: const Text('确认密钥'),
          ),
          TextButton(
            onPressed: _readingQr
                ? null
                : () => setState(() {
                    _addingTotp = false;
                    _totpInput.clear();
                    _totpError = null;
                  }),
            child: const Text('取消'),
          ),
        ],
      ),
    ] else if (_totpUri == null)
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          key: const ValueKey('account-add-totp'),
          onPressed: () => setState(() => _addingTotp = true),
          icon: const Icon(Icons.add),
          label: const Text('添加动态验证码'),
        ),
      ),
    if (_totpUri != null && !_addingTotp) ...[
      const Row(
        children: [
          Icon(
            Icons.verified_user_outlined,
            size: 18,
            color: Color(0xFF176B55),
          ),
          SizedBox(width: 8),
          Text('已配置动态验证码'),
        ],
      ),
      Wrap(
        children: [
          TextButton(
            onPressed: () => setState(() => _addingTotp = true),
            child: const Text('更换密钥'),
          ),
          TextButton(
            onPressed: () => setState(() => _totpUri = null),
            child: const Text('移除'),
          ),
        ],
      ),
    ],
    const SizedBox(height: 8),
  ]);

  Widget _expirySection() => _section('账户到期提醒', [
    if (_expiry != null) _field('到期事项', _expiryLabel),
    ExpiryInput(
      date: _expiry,
      dateOnly: _dateOnly,
      onChanged: (date, only) => setState(() {
        _expiry = date;
        _dateOnly = only;
      }),
    ),
    const SizedBox(height: 8),
  ]);

  Widget _assetsSection() => _section('账户资产', [
    for (final asset in _assets)
      AssetFields(
        key: ValueKey(asset.id),
        draft: asset,
        vault: widget.vault,
        onRemove: () => setState(() => _assets.remove(asset)),
      ),
    Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        key: const ValueKey('account-add-asset'),
        onPressed: () => setState(() => _assets.add(AssetDraft.empty())),
        icon: const Icon(Icons.add),
        label: const Text('添加资产'),
      ),
    ),
    const SizedBox(height: 8),
  ]);

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFFF7F8F5),
    appBar: AppBar(
      leading: widget.onClose == null
          ? null
          : BackButton(onPressed: widget.onClose),
      title: Text(widget.account == null ? '添加账户' : '编辑账户'),
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: 12),
          child: TextButton(
            key: const ValueKey('account-save'),
            onPressed: _busy || _readingQr ? null : _save,
            child: Text(_busy ? '保存中…' : '保存'),
          ),
        ),
      ],
    ),
    body: SafeArea(
      child: Form(
        key: _form,
        child: SingleChildScrollView(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 36),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _section('账户信息', [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Row(
                        children: [
                          const Icon(Icons.apps_outlined, size: 18),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              '所属平台 · ${widget.platform.name}',
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    _field(
                      '账户别名',
                      _label,
                      key: const ValueKey('account-label'),
                    ),
                    _field(
                      '用户名 / 邮箱',
                      _username,
                      key: const ValueKey('account-username'),
                    ),
                    LoginAccountPicker(
                      accountId: _accountId,
                      platformId: widget.platform.id,
                      accounts: widget.accounts,
                      value: _loginAccountId,
                      onChanged: _busy
                          ? null
                          : (id) => setState(() {
                              _loginAccountId = id;
                              _saveError = null;
                            }),
                    ),
                    _field(
                      _loginAccountId == null ? '密码' : '本平台密码（可选）',
                      _password,
                      key: const ValueKey('account-password'),
                      type: TextInputType.visiblePassword,
                      secret: true,
                    ),
                    _field('网址', _website, type: TextInputType.url),
                  ]),
                  _totpSection(),
                  _expirySection(),
                  _assetsSection(),
                  _section('备注', [
                    _field(
                      '备注内容',
                      _notes,
                      lines: 3,
                      type: TextInputType.multiline,
                    ),
                  ]),
                  if (_saveError != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        _saveError!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  FilledButton.icon(
                    onPressed: _busy || _readingQr ? null : _save,
                    icon: const Icon(Icons.check),
                    label: Text(_busy ? '保存中…' : '保存账户'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
