import 'package:flutter/material.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// Draws [tvFocusRing] in [shape] around [child] on TV, while the nearest [Focus] above it is focused itself.
///
/// For widgets that have no focus style of their own: place it inside their [InkWell],
/// so that the ink well's [Focus] is the nearest one and this rebuilds when it gains or loses focus.
/// A focused button inside the ink well, such as a trailing [IconButton], draws its own ring instead of this one.
/// For widgets that keep their focus node inside, such as [PopupMenuButton] or [DropdownButton], use [TvFocusRing.around].
class TvFocusRing extends StatelessWidget {
  final OutlinedBorder shape;
  final bool _around;
  final Widget child;

  const TvFocusRing({required this.shape, required this.child}) : _around = false;

  /// Draws the ring while anything inside [child] has focus.
  ///
  /// Placed outside the widget, so the ring is not cut off by a clip of the widget.
  const TvFocusRing.around({required this.shape, required this.child}) : _around = true;

  @override
  Widget build(BuildContext context) {
    if (!context.watch(tvProvider)) {
      return child;
    }

    if (_around) {
      // Never focused itself, but has focus while a descendant has.
      return Focus(
        canRequestFocus: false,
        skipTraversal: true,
        child: Builder(builder: _buildRing),
      );
    }

    return _buildRing(context);
  }

  Widget _buildRing(BuildContext context) {
    // Always wrapped, so that gaining focus does not rebuild the child from scratch.
    final node = Focus.of(context);
    final focused = _around ? node.hasFocus : node.hasPrimaryFocus;
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: ShapeDecoration(shape: focused ? shape.copyWith(side: tvFocusRing(Theme.of(context).colorScheme)) : shape),
      child: child,
    );
  }
}
