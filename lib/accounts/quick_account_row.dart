import 'dart:async';

import 'package:flutter/material.dart';

import '../ui/l10n.dart';
import '../ui/style.dart';
import '../vault/vault.dart';
import 'account_clipboard.dart';
import 'totp.dart';

/// A platform's expanded account. Only its own credentials may be copied.
class QuickAccountRow extends StatelessWidget {
  const QuickAccountRow({
    super.key,
    required this.account,
    this.provider,
    required this.onOpen,
  });

  final VaultAccount account;
  final VaultAccount? provider;
  final VoidCallback onOpen;

  Widget _identity() {
    final linked = provider;
    final title =
        [
          account.label,
          account.username,
          if (linked != null) ...[linked.label, linked.username],
        ].where((s) => s.isNotEmpty).firstOrNull ??
        tr('未命名账户', 'Untitled account');
    final subtitle = [
      if (account.label.isNotEmpty && account.username.isNotEmpty)
        account.username,
      if (linked != null)
        tr('使用 ${linked.platform} 登录', 'Sign in with ${linked.platform}')
      else if (account.loginAccountId != null)
        tr('关联登录账户不可用', 'Linked account unavailable'),
    ].join(' · ');
    final count = account.assets.length;
    return InkWell(
      onTap: onOpen,
      borderRadius: BorderRadius.circular(10),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: ink,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (subtitle.isNotEmpty)
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: slate, fontSize: 13),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 100),
              child: Text(
                count == 0
                    ? tr('详情', 'Details')
                    : tr('$count 项资产', englishCount(count, 'asset')),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: slate, fontSize: 12),
              ),
            ),
            const Icon(Icons.chevron_right_rounded, color: slate, size: 18),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      const Divider(height: 1, color: line),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final uri = account.otpauthUri;
            final hasCode = uri != null && uri.isNotEmpty;
            final hasPassword = account.password.isNotEmpty;
            final identity = _identity();
            if (!hasCode && !hasPassword) return identity;
            final actions = Row(
              children: [
                if (hasCode) Expanded(flex: 6, child: _QuickCode(uri: uri)),
                if (hasCode && hasPassword) const SizedBox(width: 8),
                if (hasPassword)
                  Expanded(
                    flex: 4,
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: leaf,
                        side: const BorderSide(color: line),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(11),
                        ),
                        padding: const EdgeInsets.symmetric(horizontal: 7),
                        minimumSize: const Size(0, 44),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () => copyAccountValue(
                        context,
                        account.password,
                        tr('密码', 'password'),
                      ),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(
                          children: [
                            const Icon(Icons.copy_outlined, size: 16),
                            const SizedBox(width: 5),
                            Text(
                              tr('复制密码', 'Copy password'),
                              style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            );
            final actionWidth =
                (hasCode ? 162.0 : 0.0) +
                (hasPassword ? (isEnglish ? 138.0 : 108.0) : 0.0);
            if (constraints.maxWidth >= 508 &&
                MediaQuery.textScalerOf(context).scale(14) <= 18) {
              return Row(
                children: [
                  Expanded(child: identity),
                  const SizedBox(width: 14),
                  SizedBox(width: actionWidth, child: actions),
                ],
              );
            }
            return Column(
              children: [identity, const SizedBox(height: 6), actions],
            );
          },
        ),
      ),
    ],
  );
}

class _QuickCode extends StatefulWidget {
  const _QuickCode({required this.uri});
  final String uri;

  @override
  State<_QuickCode> createState() => _QuickCodeState();
}

class _QuickCodeState extends State<_QuickCode> with WidgetsBindingObserver {
  TotpCredential? _credential;
  Timer? _timer;
  bool _visible = false;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible =
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) != false;
    _refresh();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    setState(_refresh);
  }

  @override
  void didUpdateWidget(_QuickCode oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uri != widget.uri) _refresh();
  }

  void _refresh() {
    _timer?.cancel();
    _credential = null;
    if (!_foreground || !_visible) return;
    try {
      _credential = TotpCredential.parse(widget.uri);
      _timer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => setState(() {}),
      );
    } on FormatException {
      // The account remains accessible to rebind an invalid authenticator.
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible || !_foreground) return const SizedBox(height: 44);
    final config = _credential;
    if (config == null) {
      return Text(
        tr('密钥无效，请重新绑定', 'Invalid 2FA key'),
        style: const TextStyle(color: slate, fontSize: 12),
      );
    }
    final now = DateTime.now();
    final code = config.codeAt(now);
    final mid = code.length ~/ 2;
    final remaining = config.remainingAt(now);
    return Tooltip(
      message: tr('复制验证码', 'Copy verification code'),
      child: TextButton(
        style: TextButton.styleFrom(
          foregroundColor: leaf,
          backgroundColor: const Color(0xffe7efe8),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(11),
          ),
          minimumSize: const Size(0, 44),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
        ),
        // Re-read the time on tap, including taps on the rollover boundary.
        onPressed: () => copyAccountValue(
          context,
          config.codeAt(DateTime.now()),
          tr('验证码', 'verification code'),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            children: [
              SizedBox.square(
                dimension: 24,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    SizedBox.expand(
                      child: CircularProgressIndicator(
                        value: remaining / config.period,
                        strokeWidth: 2,
                        color: leaf,
                        backgroundColor: Colors.white,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(3),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '$remaining',
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    '2FA',
                    style: TextStyle(
                      fontSize: 10,
                      height: 1.1,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    '${code.substring(0, mid)} ${code.substring(mid)}',
                    style: const TextStyle(
                      fontFeatures: [FontFeature.tabularFigures()],
                      fontSize: 17,
                      height: 1.2,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 8),
              const Icon(Icons.copy_outlined, size: 16),
            ],
          ),
        ),
      ),
    );
  }
}
