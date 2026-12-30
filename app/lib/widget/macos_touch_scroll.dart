import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:localsend_app/util/native/platform_check.dart';

/// Lets a finger scroll a vertical scroll view on Macs with a touchscreen.
///
/// Flutter reports touches on macOS as mouse events, and a mouse does not drag scroll views by default.
/// https://github.com/flutter/flutter/issues/190217
///
/// Adding [PointerDeviceKind.mouse] to [ScrollBehavior.dragDevices] is not enough:
/// a mouse drag starts after 1 px, so an unsteady click or tap would scroll instead of pressing the button.
/// Here, the drag starts after the same distance as on other touchscreens.
///
/// The [builder] must pass the given controller to the scroll view.
class MacosTouchScroll extends StatefulWidget {
  final ScrollController? controller;
  final Widget Function(ScrollController? controller) builder;

  const MacosTouchScroll({
    required this.controller,
    required this.builder,
  });

  @override
  State<MacosTouchScroll> createState() => _MacosTouchScrollState();
}

class _MacosTouchScrollState extends State<MacosTouchScroll> {
  final _fallbackController = ScrollController();
  ScrollHoldController? _hold;
  Drag? _drag;

  @override
  void dispose() {
    _fallbackController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!checkPlatform([TargetPlatform.macOS])) {
      return widget.builder(widget.controller);
    }

    final controller = widget.controller ?? _fallbackController;
    return RawGestureDetector(
      gestures: {
        _TouchSlopDragGestureRecognizer: GestureRecognizerFactoryWithHandlers<_TouchSlopDragGestureRecognizer>(
          () => _TouchSlopDragGestureRecognizer(supportedDevices: {PointerDeviceKind.mouse}),
          (recognizer) => recognizer
            ..onlyAcceptDragOnThreshold = true
            ..onDown = (_) {
              final position = controller.position;
              recognizer
                ..minFlingDistance = position.physics.minFlingDistance
                ..minFlingVelocity = position.physics.minFlingVelocity
                ..maxFlingVelocity = position.physics.maxFlingVelocity;
              if (position.physics.shouldAcceptUserOffset(position)) {
                _hold = position.hold(() => _hold = null);
              }
            }
            ..onStart = (details) {
              final position = controller.position;
              if (position.physics.shouldAcceptUserOffset(position)) {
                // Starting a drag replaces the hold and calls its disposal callback.
                _drag = position.drag(details, () => _drag = null);
              } else {
                _hold?.cancel();
              }
            }
            ..onUpdate = ((details) => _drag?.update(details))
            ..onEnd = ((details) => _drag?.end(details))
            ..onCancel = () {
              _hold?.cancel();
              _drag?.cancel();
            },
        ),
      },
      child: widget.builder(controller),
    );
  }
}

class _TouchSlopDragGestureRecognizer extends VerticalDragGestureRecognizer {
  _TouchSlopDragGestureRecognizer({super.supportedDevices});

  @override
  bool hasSufficientGlobalDistanceToAccept(PointerDeviceKind pointerDeviceKind, double? deviceTouchSlop) {
    return globalDistanceMoved.abs() > (deviceTouchSlop ?? kTouchSlop);
  }
}
