import 'dart:async';

import 'package:flutter/material.dart';

import '../ui/style.dart';
import '../vault/vault.dart';
import 'ai_client.dart';
import 'ai_tools.dart';
import 'ai_selection.dart';

class AiAssistantPage extends StatefulWidget {
  const AiAssistantPage({
    super.key,
    required this.vault,
    required this.active,
    required this.onOpen,
    required this.onChanged,
    this.createClient,
  });

  final VaultController vault;
  final bool Function() active;
  final void Function(BuildContext, AiRecordTarget) onOpen;
  final VoidCallback onChanged;
  final AiChatClient Function()? createClient;

  @override
  State<AiAssistantPage> createState() => _AiAssistantPageState();
}

class _Turn {
  _Turn(this.question);
  final String question;
  final targets = <AiRecordTarget>[];
  String? answer, error;
  bool saved = false, approved = false;
}

class _AiAssistantPageState extends State<AiAssistantPage>
    with WidgetsBindingObserver {
  final _navigator = GlobalKey<NavigatorState>();
  final _input = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  final _turns = <_Turn>[];
  late AiChatClient _client = _newClient();
  AiProviderConfig? _config;
  QiniuBackupConfig? _qiniu;
  String? _loadError, _inputError;
  bool _loading = true, _sending = false;
  int _generation = 0;
  late final _vaultSession = widget.vault.sessionGeneration;

  bool get _active =>
      mounted &&
      widget.active() &&
      widget.vault.unlocked &&
      widget.vault.sessionGeneration == _vaultSession;

  AiChatClient _newClient() => widget.createClient?.call() ?? AiChatClient();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.vault.addListener(_checkVault);
    unawaited(_loadConfig());
  }

  Future<void> _loadConfig() async {
    try {
      final config = await widget.vault.aiProviderConfig();
      final qiniu = await widget.vault.qiniuConfig();
      if (_active) {
        setState(() {
          _config = config;
          _qiniu = qiniu;
          _loadError = null;
        });
      }
    } catch (_) {
      if (_active) setState(() => _loadError = '未能读取模型设置。');
    } finally {
      if (_active) setState(() => _loading = false);
    }
  }

  void _checkVault() {
    if (!widget.vault.unlocked ||
        widget.vault.sessionGeneration != _vaultSession) {
      ++_generation;
      _client.cancel();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      ++_generation;
      _client.cancel();
    }
  }

  @override
  void dispose() {
    _generation++;
    WidgetsBinding.instance.removeObserver(this);
    widget.vault.removeListener(_checkVault);
    _client.dispose();
    _focus.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _configure(BuildContext inner) async {
    if (!_active || _loading || _sending || _loadError != null) return;
    _focus.unfocus();
    final updated = await showDialog<AiProviderConfig>(
      context: inner,
      barrierDismissible: false,
      useRootNavigator: false,
      builder: (_) => _ProviderDialog(
        initial: _config ?? AiProviderConfig.defaults,
        save: (config) async {
          if (!_active) return false;
          await widget.vault.saveAiProviderConfig(config);
          if (!_active) return false;
          widget.onChanged();
          return true;
        },
      ),
    );
    if (!_active || updated == null) return;
    final old = _config;
    final different =
        old?.provider != updated.provider ||
        old?.model != updated.model ||
        old?.baseUrl != updated.baseUrl ||
        old?.apiKey != updated.apiKey;
    if (different) {
      _generation++;
      _client.dispose();
      _client = _newClient();
    }
    setState(() {
      _config = updated;
      if (different) _turns.clear();
      _inputError = null;
    });
  }

  Future<bool> _confirm(
    BuildContext inner,
    String summary,
    bool Function() current,
  ) async {
    if (!current()) return false;
    final result = await showDialog<bool>(
      context: inner,
      useRootNavigator: false,
      builder: (dialog) => AlertDialog(
        title: const Text('确认修改'),
        content: SingleChildScrollView(child: Text(summary)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, current()),
            child: const Text('确认'),
          ),
        ],
      ),
    );
    return result == true && current();
  }

  void _scrollToLatest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
    });
  }

  Future<void> _send(BuildContext inner, {_Turn? retry}) async {
    if (!_active || _sending || _loading || _loadError != null) return;
    final text = retry?.question ?? _input.text.trim();
    if (text.isEmpty || (retry?.approved ?? false)) return;
    final config = _config;
    if (config == null || config.apiKey.isEmpty) {
      await _configure(inner);
      return;
    }
    final privacy = _PrivateText(widget.vault.accounts, config.apiKey, _qiniu);
    if (privacy.matches(text)) {
      setState(() => _inputError = '消息含有密钥或已保存的密码，请移除后再发送。');
      return;
    }
    final turn = retry ?? _Turn(text);
    if (retry == null) _input.clear();
    _focus.unfocus();
    final generation = ++_generation;
    bool current() => _active && generation == _generation;
    setState(() {
      _inputError = null;
      _sending = true;
      if (retry == null) _turns.add(turn);
      turn.error = null;
    });
    _scrollToLatest();
    final tools = AiVaultTools(
      widget.vault,
      active: current,
      confirm: (summary) async {
        final approved = await _confirm(inner, summary, current);
        if (approved) turn.approved = true;
        return approved;
      },
    );
    try {
      final answer = await _client.send(
        text: text,
        apiKey: config.apiKey,
        baseUrl: config.baseUrl,
        model: config.model,
        tools: AiVaultTools.schemas,
        runTool: (name, arguments) async {
          if (!current()) return {'error': '本次操作已结束。'};
          final result = await tools.run(name, arguments);
          if (!current()) return {'error': '本次操作已结束。'};
          if (result.changed) widget.onChanged();
          setState(() {
            turn.saved |= result.changed;
            for (final target in result.targets) {
              if (!turn.targets.any(
                (t) =>
                    t.kind == target.kind &&
                    t.id == target.id &&
                    t.accountId == target.accountId,
              )) {
                turn.targets.add(target);
              }
            }
          });
          if (privacy.containsPrivateValue(result.data)) {
            return {
              'status': result.changed ? 'saved' : 'private',
              'message': '记录中含有机密文本，已省略返回内容。请用户在秘箱内查看。',
            };
          }
          return result.data;
        },
      );
      if (current()) setState(() => turn.answer = answer);
    } on AiChatCancelled {
      if (current()) setState(() => turn.error = '已停止回复。');
    } on AiChatException catch (e) {
      if (current()) setState(() => turn.error = e.message);
    } catch (_) {
      if (current()) setState(() => turn.error = '暂时无法完成这次请求。');
    } finally {
      if (current()) setState(() => _sending = false);
    }
  }

  void _stop() {
    ++_generation;
    _client.cancel();
    setState(() {
      _sending = false;
      _turns.last.error = '已停止回复。';
    });
  }

  @override
  Widget build(BuildContext context) => NavigatorPopHandler<Object?>(
    onPopWithResult: (v) => _navigator.currentState?.pop(v),
    child: Navigator(
      key: _navigator,
      pages: [MaterialPage<void>(child: Builder(builder: _page))],
      onDidRemovePage: (_) {},
    ),
  );

  Widget _page(BuildContext inner) => Scaffold(
    appBar: AppBar(
      leading: BackButton(onPressed: () => Navigator.of(context).maybePop()),
      title: const Text('AI 助手'),
      actions: [
        IconButton(
          tooltip: '模型设置',
          onPressed: _loading || _sending || _loadError != null
              ? null
              : () => _configure(inner),
          icon: const Icon(Icons.tune_rounded),
        ),
      ],
    ),
    body: SafeArea(
      top: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Column(
            children: [
              Expanded(
                child: _turns.isEmpty
                    ? _welcome(inner)
                    : ListView.builder(
                        controller: _scroll,
                        reverse: true,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 12,
                        ),
                        itemCount: _turns.length,
                        findChildIndexCallback: (key) {
                          final turn = (key as ObjectKey).value as _Turn;
                          final index = _turns.lastIndexOf(turn);
                          return index < 0 ? null : _turns.length - 1 - index;
                        },
                        itemBuilder: (_, index) {
                          final turn = _turns[_turns.length - 1 - index];
                          return _turnView(inner, turn, index == 0);
                        },
                      ),
              ),
              if (_inputError != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    _inputError!,
                    style: TextStyle(color: Theme.of(inner).colorScheme.error),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 12, 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _input,
                        focusNode: _focus,
                        onTapOutside: (_) => _focus.unfocus(),
                        minLines: 1,
                        maxLines: 4,
                        enabled: !_loading && _loadError == null,
                        textInputAction: TextInputAction.send,
                        enableIMEPersonalizedLearning: false,
                        onSubmitted: (_) => _send(inner),
                        onChanged: (_) {
                          if (_inputError != null) {
                            setState(() => _inputError = null);
                          }
                        },
                        decoration: const InputDecoration(
                          hintText: '给 AI 助手发消息',
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    ValueListenableBuilder<TextEditingValue>(
                      valueListenable: _input,
                      builder: (_, value, _) => IconButton.filled(
                        tooltip: _sending ? '停止回复' : '发送消息',
                        onPressed: _sending
                            ? _stop
                            : value.text.trim().isEmpty ||
                                  _loading ||
                                  _loadError != null
                            ? null
                            : () => _send(inner),
                        icon: Icon(
                          _sending
                              ? Icons.stop_rounded
                              : Icons.arrow_upward_rounded,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _welcome(BuildContext inner) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_loadError != null) {
      return Center(
        child: TextButton(
          onPressed: () {
            setState(() => _loading = true);
            unawaited(_loadConfig());
          },
          child: Text('$_loadError 点击重试'),
        ),
      );
    }
    final config = _config;
    final ready = config != null && config.apiKey.isNotEmpty;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              ready ? '想在秘箱里做什么？' : '连接你的 AI 模型',
              style: Theme.of(inner).textTheme.titleLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              ready
                  ? '对话和操作所需的记录摘要将发送给 ${config.provider}（${config.model}）。'
                  : '在模型设置中填写 API 密钥。你发送的消息和操作所需的记录摘要会交给所选厂商。',
              textAlign: TextAlign.center,
              style: const TextStyle(color: slate),
            ),
            const SizedBox(height: 16),
            if (!ready)
              FilledButton.icon(
                onPressed: () => _configure(inner),
                icon: const Icon(Icons.tune_rounded),
                label: const Text('配置模型'),
              )
            else
              ActionChip(
                avatar: const Icon(Icons.event_outlined, size: 18),
                label: const Text('下个月有哪些资产到期？'),
                onPressed: () {
                  _input.text = '下个月有哪些资产到期？';
                  _focus.requestFocus();
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _turnView(BuildContext inner, _Turn turn, bool last) {
    final busy = last && _sending;
    final theme = Theme.of(inner);
    Widget message(String text) => AiMessageText(
      text,
      onSelectText: () {
        if (!_active) return;
        showDialog<void>(
          context: inner,
          useRootNavigator: false,
          useSafeArea: false,
          builder: (_) => AiSelectionReader(text),
        );
      },
    );
    return Padding(
      key: ObjectKey(turn),
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Align(
            alignment: Alignment.centerRight,
            child: Container(
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(14),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: message(turn.question),
            ),
          ),
          const SizedBox(height: 12),
          if (turn.saved)
            const Padding(
              padding: EdgeInsets.only(bottom: 6),
              child: Text(
                '已在秘箱保存更改',
                style: TextStyle(color: leaf, fontWeight: FontWeight.w600),
              ),
            ),
          if (turn.answer != null) message(turn.answer!),
          if (busy) const LinearProgressIndicator(semanticsLabel: '正在处理'),
          if (turn.error != null) ...[
            Text(turn.error!, style: TextStyle(color: theme.colorScheme.error)),
            if (turn.approved && !turn.saved) const Text('请先打开相关记录核对这次修改。'),
            if (last && !turn.approved && !_sending)
              TextButton.icon(
                onPressed: () => _send(inner, retry: turn),
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('重试'),
              ),
          ],
          if (turn.targets.isNotEmpty && !busy)
            if (turn.targets.length == 1)
              TextButton.icon(
                onPressed: _sending
                    ? null
                    : () => widget.onOpen(inner, turn.targets.single),
                icon: const Icon(Icons.open_in_new, size: 17),
                label: Text(
                  '打开${_kind(turn.targets.single.kind)} · ${turn.targets.single.label}',
                ),
              )
            else
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                title: Text('查看 ${turn.targets.length} 条相关记录'),
                children: [
                  for (final target in turn.targets)
                    ListTile(
                      title: Text(target.label),
                      subtitle: Text(_kind(target.kind)),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: _sending
                          ? null
                          : () => widget.onOpen(inner, target),
                    ),
                ],
              ),
        ],
      ),
    );
  }

  String _kind(String kind) => switch (kind) {
    'account' => '账户',
    'asset' => '资产',
    'platform' => '平台',
    'note' => '备忘录',
    _ => '记录',
  };
}

// This per-turn check runs locally. It also covers secrets copied into names
// or titles that would otherwise pass the tools' field allowlist.
class _PrivateText {
  _PrivateText(
    Iterable<VaultAccount> accounts,
    String apiKey,
    QiniuBackupConfig? qiniu,
  ) {
    keys.addAll([apiKey, ?qiniu?.accessKey, ?qiniu?.secretKey]);
    for (final account in accounts) {
      if (account.password.isNotEmpty) keys.add(account.password);
      final token = account.otpauthUri;
      if (token == null || token.isEmpty) continue;
      try {
        final seed = Uri.tryParse(token)?.queryParameters['secret'] ?? token;
        if (seed.isNotEmpty) seeds.add(seed.toUpperCase());
      } on FormatException {
        // Older records may have unparseable OTP links.
      }
    }
  }

  final keys = <String>{};
  final seeds = <String>{};
  static final keyPattern = RegExp(r'\bsk-[A-Za-z0-9_-]{12,}');

  bool matches(String value) {
    if (value.toLowerCase().contains('otpauth://') ||
        keyPattern.hasMatch(value)) {
      return true;
    }
    for (final key in keys) {
      if (key.length >= 8 && value.contains(key) ||
          key.length >= 4 && value == key) {
        return true;
      }
    }
    final upper = value.toUpperCase();
    return seeds.any((seed) => seed.length >= 8 && upper.contains(seed));
  }

  bool containsPrivateValue(Object? value) => switch (value) {
    String() => matches(value),
    Map() => value.values.any(containsPrivateValue),
    List() => value.any(containsPrivateValue),
    _ => false,
  };
}

class _ProviderDialog extends StatefulWidget {
  const _ProviderDialog({required this.initial, required this.save});
  final AiProviderConfig initial;
  final Future<bool> Function(AiProviderConfig config) save;

  @override
  State<_ProviderDialog> createState() => _ProviderDialogState();
}

class _ProviderDialogState extends State<_ProviderDialog> {
  final form = GlobalKey<FormState>();
  late final provider = TextEditingController(text: widget.initial.provider);
  late final endpoint = TextEditingController(text: widget.initial.baseUrl);
  late final model = TextEditingController(text: widget.initial.model);
  final keyField = TextEditingController();
  bool saving = false;
  String? error;
  bool get canReuseKey =>
      widget.initial.apiKey.isNotEmpty &&
      provider.text.trim() == widget.initial.provider &&
      endpoint.text.trim() == widget.initial.baseUrl;

  @override
  void dispose() {
    for (final field in [provider, endpoint, model, keyField]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> submit() async {
    if (saving || !form.currentState!.validate()) return;
    final config = AiProviderConfig(
      provider: provider.text.trim(),
      baseUrl: endpoint.text.trim(),
      model: model.text.trim(),
      apiKey: keyField.text.trim().isEmpty
          ? widget.initial.apiKey
          : keyField.text.trim(),
    );
    setState(() {
      saving = true;
      error = null;
    });
    try {
      if (await widget.save(config) && mounted) Navigator.pop(context, config);
    } catch (_) {
      if (mounted) setState(() => error = '未能保存模型设置，请重试。');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Widget field(
    TextEditingController c,
    String label, {
    bool secret = false,
    bool destination = false,
    String? hint,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextFormField(
      controller: c,
      enabled: !saving,
      obscureText: secret,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      keyboardType: secret
          ? TextInputType.visiblePassword
          : c == endpoint
          ? TextInputType.url
          : TextInputType.text,
      decoration: InputDecoration(labelText: label, hintText: hint),
      onChanged: destination
          ? (_) {
              // A key entered for one endpoint must never follow a host edit.
              keyField.clear();
              setState(() {});
            }
          : null,
      validator: (input) {
        final value = input?.trim() ?? '';
        if (value.isEmpty) return secret && canReuseKey ? null : '请填写$label';
        if (c == endpoint) {
          try {
            AiChatClient.completionsEndpoint(value);
          } on AiChatException catch (e) {
            return e.message;
          }
        }
        return null;
      },
    ),
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !saving,
    child: AlertDialog(
      title: const Text('模型设置'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Form(
            key: form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                field(provider, '厂商名称', destination: true),
                field(
                  endpoint,
                  '接口地址',
                  destination: true,
                  hint: '兼容 Chat Completions 的 HTTPS 地址',
                ),
                field(model, '模型名称'),
                field(
                  keyField,
                  'API 密钥',
                  secret: true,
                  hint: canReuseKey ? '已保存，留空沿用' : null,
                ),
                const Text(
                  '密钥随保险箱加密保存。更换模型或连接设置后会开始新对话。',
                  style: TextStyle(color: slate),
                ),
                if (error != null)
                  Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: saving ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: saving ? null : submit,
          child: const Text('保存设置'),
        ),
      ],
    ),
  );
}
