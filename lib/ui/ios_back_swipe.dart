import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/foundation.dart';

/// Back navigation for iPhone screens rendered within the same Flutter route.
class IosBackSwipe extends StatelessWidget {
  const IosBackSwipe({
    super.key,
    required this.child,
    required this.onBack,
    this.enabled = true,
  });

  final Widget child;
  final VoidCallback onBack;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.iOS) return child;
    final size = MediaQuery.sizeOf(context);
    final padding = MediaQuery.viewPaddingOf(context);
    return RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      excludeFromSemantics: true,
      gestures: {
        if (enabled)
          _EdgeDrag: GestureRecognizerFactoryWithHandlers<_EdgeDrag>(
            _EdgeDrag.new,
            (drag) {
              drag.edgeWidth = math.max(24, padding.left);
              drag.onDown = (d) => drag.origin = d.globalPosition;
              drag.onEnd = (d) {
                if (!context.mounted ||
                    ModalRoute.isCurrentOf(context) == false) {
                  return;
                }
                final distance = d.globalPosition - drag.origin;
                final speed = d.primaryVelocity ?? 0;
                final farEnough =
                    distance.dx >= (size.width / 3).clamp(88, 150);
                final flick = distance.dx >= 36 && speed >= 650;
                if (!drag.cancelled &&
                    distance.dx > distance.dy.abs() &&
                    speed > -650 &&
                    (farEnough || flick)) {
                  onBack();
                }
              };
            },
          ),
      },
      child: child,
    );
  }
}

class _EdgeDrag extends HorizontalDragGestureRecognizer {
  _EdgeDrag() : super(supportedDevices: const {PointerDeviceKind.touch});
  double edgeWidth = 24;
  Offset origin = Offset.zero;
  bool cancelled = false;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      event.position.dx >= 0 &&
      event.position.dx <= edgeWidth &&
      super.isPointerAllowed(event);

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerDownEvent) cancelled = false;
    if (event is PointerCancelEvent) cancelled = true;
    super.handleEvent(event);
  }
}
