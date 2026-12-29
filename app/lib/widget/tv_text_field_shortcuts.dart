import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// Lets Up and Down leave a focused text field on TV, where a remote has no other key to do so.
///
/// By default they only move the cursor to the start or end of a single-line field, so a dialog that autofocuses its text field
/// traps the remote: its buttons can't be reached and the only way out is Back.
/// Left and Right still move the cursor. During composition, the IME gets first use of Up and Down to navigate candidates.
///
/// Placed in [WidgetsApp.builder], below [DefaultTextEditingShortcuts], so these bindings take precedence for every route.
/// `ignoreTextFields: false` is needed because text fields ignore the default [DirectionalFocusIntent].
class TvTextFieldShortcuts extends StatelessWidget {
  final Widget child;

  const TvTextFieldShortcuts({required this.child});

  static const _shortcuts = <ShortcutActivator, Intent>{
    _ComposingArrow(LogicalKeyboardKey.arrowUp): DoNothingAndStopPropagationIntent(),
    _ComposingArrow(LogicalKeyboardKey.arrowDown): DoNothingAndStopPropagationIntent(),
    SingleActivator(LogicalKeyboardKey.arrowUp): DirectionalFocusIntent(TraversalDirection.up, ignoreTextFields: false),
    SingleActivator(LogicalKeyboardKey.arrowDown): DirectionalFocusIntent(TraversalDirection.down, ignoreTextFields: false),
  };

  @override
  Widget build(BuildContext context) {
    if (!context.watch(tvProvider)) {
      return child;
    }

    return Shortcuts(
      shortcuts: _shortcuts,
      child: child,
    );
  }
}

/// Match before focus traversal, without consuming a candidate key in Flutter.
class _ComposingArrow extends SingleActivator {
  const _ComposingArrow(super.trigger);

  @override
  bool accepts(KeyEvent event, HardwareKeyboard state) {
    if (!super.accepts(event, state)) return false;
    final field = primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>();
    if (field == null || field.obscureText) return false;
    final value = field.controller.value;
    return value.isComposingRangeValid && !value.composing.isCollapsed;
  }
}
