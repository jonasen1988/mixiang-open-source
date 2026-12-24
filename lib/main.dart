import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'ui/gate.dart';
import 'ui/style.dart';
import 'vault/vault.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const KeyfolioApp());
}

class KeyfolioApp extends StatefulWidget {
  const KeyfolioApp({super.key, this.vault});
  final VaultController? vault;
  @override
  State<KeyfolioApp> createState() => _KeyfolioAppState();
}

class _KeyfolioAppState extends State<KeyfolioApp> {
  late final vault = widget.vault ?? VaultController();
  final routes = _VaultRoutes();
  final background = ValueNotifier(false);
  @override
  void dispose() {
    background.dispose();
    if (widget.vault == null) vault.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: vaultAppName,
    debugShowCheckedModeBanner: false,
    theme: vaultTheme(),
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    navigatorObservers: [routes],
    // The navigator also contains plugin pages and their dialogs, above
    // VaultGate. Cover the whole stack without throwing away its State.
    builder: (context, child) => ValueListenableBuilder<bool>(
      valueListenable: background,
      child: MediaQuery(
        data: _dialogMetrics(context),
        child: Semantics(
          container: true,
          explicitChildNodes: true,
          child: child,
        ),
      ),
      builder: (_, hidden, content) => Offstage(
        offstage: hidden,
        child: ExcludeFocus(excluding: hidden, child: content!),
      ),
    ),
    home: VaultGate(
      vault: vault,
      background: background,
      closeTransientRoutes: routes.dismiss,
    ),
  );
}

// During an iOS keyboard dismissal, a spring frame can report a negative
// inset. Dialog adds this to its padding. Keep the navigator mounted while
// normalizing only that frame, preserving all positive keyboard insets.
MediaQueryData _dialogMetrics(BuildContext context) {
  final media = MediaQuery.of(context);
  final insets = media.viewInsets;
  if (insets.bottom >= 0) return media;
  return media.copyWith(viewInsets: insets.copyWith(bottom: 0));
}

// Dismiss account details and dialogs without animating sensitive contents
// above the lock screen when the application returns from the background.
class _VaultRoutes extends NavigatorObserver {
  final _stack = <Route<dynamic>>[];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _stack.add(route);
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.remove(route);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _stack.remove(route);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final index = oldRoute == null ? -1 : _stack.indexOf(oldRoute);
    if (index >= 0 && newRoute != null) _stack[index] = newRoute;
  }

  void dismiss() {
    for (final route in _stack.skip(1).toList().reversed) {
      route.navigator?.removeRoute(route);
    }
  }
}
