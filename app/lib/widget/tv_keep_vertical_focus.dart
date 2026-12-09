import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// On TV, keeps Up and Down inside [child] while it has focus: they move to the next control above or below,
/// and do nothing at the first and last control. Left and Right are unchanged.
///
/// For a vertical menu next to the page, such as the side menu: directional focus otherwise continues from its last item
/// into whatever control of the page is closest below.
class TvKeepVerticalFocus extends StatefulWidget {
  final Widget child;

  const TvKeepVerticalFocus({required this.child});

  @override
  State<TvKeepVerticalFocus> createState() => _TvKeepVerticalFocusState();
}

class _TvKeepVerticalFocusState extends State<TvKeepVerticalFocus> {
  // Never focused itself, but receives the key events of the focused control inside.
  final _node = FocusNode(debugLabel: 'TvKeepVerticalFocus', canRequestFocus: false, skipTraversal: true);

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }

    final bool down;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      down = true;
    } else if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      down = false;
    } else {
      return KeyEventResult.ignored;
    }

    final focused = FocusManager.instance.primaryFocus;
    if (focused == null) {
      return KeyEventResult.ignored;
    }

    final y = focused.rect.center.dy;
    FocusNode? next;
    for (final candidate in _node.traversalDescendants) {
      final candidateY = candidate.rect.center.dy;
      if (down ? candidateY <= y : candidateY >= y) {
        continue;
      }
      if (next == null || (down ? candidateY < next.rect.center.dy : candidateY > next.rect.center.dy)) {
        next = candidate;
      }
    }

    next?.requestFocus();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    if (!context.watch(tvProvider)) {
      return widget.child;
    }

    return Focus(
      focusNode: _node,
      onKeyEvent: _onKeyEvent,
      child: widget.child,
    );
  }
}
