import 'dart:math' as math;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'l10n.dart';
import 'style.dart';

enum _Kind {
  digits('123', '0123456789'),
  letters('ABC', 'ABCDEFGHIJKLMNOPQRSTUVWXYZ');

  const _Kind(this.icon, this.order);
  final String icon, order;

  String get label => this == digits
      ? tr('按首位数字定位', 'Jump by first digit')
      : tr('按首字母定位', 'Jump by first letter');

  List<String> items(Set<String> groups) =>
      order.split('').where(groups.contains).toList();
}

/// The picker stays in the library's bounds and disappears with the vault.
class PlatformJump extends StatefulWidget {
  const PlatformJump({
    super.key,
    required this.groups,
    required this.onSelected,
    required this.child,
    this.initialPosition = Alignment.centerLeft,
    this.onMoved,
  });

  final Set<String> groups;
  final ValueChanged<String> onSelected;
  final Widget child;
  final Alignment initialPosition;
  final ValueChanged<Alignment>? onMoved;

  @override
  State<PlatformJump> createState() => _PlatformJumpState();
}

class _PlatformJumpState extends State<PlatformJump> {
  final _focus = FocusNode(skipTraversal: true);
  _Kind? _active;

  @override
  void didUpdateWidget(PlatformJump oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_active?.items(widget.groups).isEmpty == true) _active = null;
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _close() => setState(() => _active = null);

  void _select(String key) {
    _close();
    widget.onSelected(key);
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    final kind = _active;
    final keyboard = HardwareKeyboard.instance;
    if (kind == null ||
        event is! KeyDownEvent ||
        keyboard.isAltPressed ||
        keyboard.isControlPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _close();
      return KeyEventResult.handled;
    }
    final key = (event.character ?? event.logicalKey.keyLabel).toUpperCase();
    if (!kind.items(widget.groups).contains(key)) return KeyEventResult.ignored;
    _select(key);
    return KeyEventResult.handled;
  }

  Widget _toggle(_Kind kind) {
    final current = _active == kind;
    return Semantics(
      expanded: current,
      label: kind.label,
      child: _button(
        kind.icon,
        () {
          _focus.requestFocus();
          setState(() => _active = current ? null : kind);
        },
        rail: true,
        selected: current,
      ),
    );
  }

  Widget _button(
    String label,
    VoidCallback onTap, {
    bool rail = false,
    bool selected = false,
  }) => Material(
    color: selected ? leaf : (rail ? Colors.white : const Color(0xffe5efe6)),
    borderRadius: BorderRadius.circular(rail ? 22 : 10),
    clipBehavior: Clip.antiAlias,
    child: Semantics(
      button: true,
      child: InkWell(
        onTap: onTap,
        child: SizedBox.square(
          dimension: _buttonSize,
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                style: TextStyle(
                  fontSize: rail ? 13 : 16,
                  fontWeight: FontWeight.w700,
                  color: selected ? Colors.white : leaf,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  static const _inset = 8.0;
  static const _buttonSize = 44.0;
  late Alignment _position = widget.initialPosition;

  void _move(DragUpdateDetails details, Size travel) {
    double move(double current, double delta, double extent) =>
        extent <= 0 ? current : (current + 2 * delta / extent).clamp(-1.0, 1.0);
    setState(() {
      _active = null;
      _position = Alignment(
        move(_position.x, details.delta.dx, travel.width),
        move(_position.y, details.delta.dy, travel.height),
      );
    });
    widget.onMoved?.call(_position);
  }

  Widget _handle(List<_Kind> kinds, Size travel) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    excludeFromSemantics: true,
    dragStartBehavior: DragStartBehavior.down,
    onPanUpdate: (details) => _move(details, travel),
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: Material(
        color: Colors.white,
        shape: const StadiumBorder(side: BorderSide(color: line)),
        elevation: 3,
        shadowColor: ink.withValues(alpha: .22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _toggle(kinds.first),
            if (kinds.length == 2) ...[
              const SizedBox(width: 22, child: Divider(height: 5)),
              _toggle(kinds.last),
            ],
          ],
        ),
      ),
    ),
  );

  // Each result is a full, uninterrupted rectangle that a control can occupy.
  Iterable<Rect> _freeSpace(Rect area, Rect blocked) sync* {
    if (!area.overlaps(blocked)) {
      yield area;
      return;
    }
    if (area.left < blocked.left) {
      yield Rect.fromLTRB(area.left, area.top, blocked.left, area.bottom);
    }
    if (area.right > blocked.right) {
      yield Rect.fromLTRB(blocked.right, area.top, area.right, area.bottom);
    }
    if (area.top < blocked.top) {
      yield Rect.fromLTRB(area.left, area.top, area.right, blocked.top);
    }
    if (area.bottom > blocked.bottom) {
      yield Rect.fromLTRB(area.left, blocked.bottom, area.right, area.bottom);
    }
  }

  Rect _place(Size size, Rect room, Offset center) =>
      Offset(
        (center.dx - size.width / 2).clamp(
          room.left,
          math.max(room.left, room.right - size.width),
        ),
        (center.dy - size.height / 2).clamp(
          room.top,
          math.max(room.top, room.bottom - size.height),
        ),
      ) &
      size;

  Widget _panel(_Kind kind, Rect area, Rect handle) {
    final keys = kind.items(widget.groups);
    final rooms = _freeSpace(area, handle.inflate(_inset)).toList();
    // Prefer full-size touch targets, then fewer rows and a short reach.
    var scale = 0.0;
    var columns = 1;
    var rect = Rect.zero;
    const step = _buttonSize + 4;
    for (var n = math.min(7, keys.length); n >= 1; n--) {
      // Two 10px insets, no trailing 4px gap.
      final rows = (keys.length / n).ceil();
      // Balance the rows, e.g. eight letters use 4+4 instead of 7+1.
      if (n > (keys.length / rows).ceil()) continue;
      final grid = Size(n * step + 16, rows * step + 16);
      for (final room in rooms) {
        final fit = math.min(
          1.0,
          math.min(room.width / grid.width, room.height / grid.height),
        );
        if (fit < scale) continue;
        final candidate = _place(grid * fit, room, handle.center);
        if (fit == scale &&
            (candidate.center - handle.center).distanceSquared >=
                (rect.center - handle.center).distanceSquared) {
          continue;
        }
        scale = fit;
        columns = n;
        rect = candidate;
      }
      if (scale == 1) break;
    }
    if (rect.isEmpty) return const SizedBox.shrink();
    return Positioned.fromRect(
      rect: rect,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Material(
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: const BorderSide(color: line),
          ),
          elevation: 8,
          shadowColor: ink.withValues(alpha: .28),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: SizedBox(
              width: columns * step - 4,
              child: Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  for (final key in keys) _button(key, () => _select(key)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _overlay(List<_Kind> kinds, Size size) {
    final area = (Offset.zero & size).deflate(_inset);
    if (area.isEmpty) return const SizedBox.shrink();
    final handleSize = Size(
      math.min(area.width, _buttonSize),
      math.min(
        area.height,
        kinds.length == 2 ? 2 * _buttonSize + 5 : _buttonSize,
      ),
    );
    final handle = _position.inscribe(handleSize, area);
    final travel = Size(area.width - handle.width, area.height - handle.height);
    return Stack(
      children: [
        Positioned.fromRect(rect: handle, child: _handle(kinds, travel)),
        if (_active case final kind?) _panel(kind, area, handle),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final kinds = _Kind.values
        .where((k) => k.items(widget.groups).isNotEmpty)
        .toList();
    // Keep the child's element and focus stable as a search empties/refills.
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeFocus(excluding: _active != null, child: widget.child),
        if (_active != null)
          ModalBarrier(
            color: Colors.transparent,
            onDismiss: _close,
            semanticsLabel: tr('关闭快速定位', 'Close quick jump'),
          ),
        if (kinds.isNotEmpty)
          Focus(
            key: const ValueKey('platform-jump'),
            focusNode: _focus,
            onKeyEvent: _key,
            child: LayoutBuilder(
              builder: (_, bounds) => _overlay(kinds, bounds.biggest),
            ),
          ),
      ],
    );
  }
}
