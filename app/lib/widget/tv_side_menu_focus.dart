import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// Lays out a vertical [menu] at the start side and the [page] next to it, like a [Row] with the page [Expanded].
///
/// On TV, moving between them with the D-pad no longer goes to whatever control is closest:
/// - Up and Down stay inside the menu, and do nothing at its first and last item.
/// - Towards the page (Right in a left-to-right layout), the menu enters the page on the control that was focused when it was
///   left, or else on the first visible control of the page, in reading order.
/// - Towards the menu, a control of the page with no other control of the page in its row goes to the [selectedIndex] item
///   of the menu.
///
/// The focusable controls of [menu] must be its items, in order from top to bottom.
class TvSideMenuFocus extends StatefulWidget {
  final Widget? menu;
  final int selectedIndex;
  final Widget page;

  const TvSideMenuFocus({required this.menu, required this.selectedIndex, required this.page});

  @override
  State<TvSideMenuFocus> createState() => _TvSideMenuFocusState();
}

class _TvSideMenuFocusState extends State<TvSideMenuFocus> {
  // Never focused themselves, but receive the key events of the focused control inside.
  final _menuNode = FocusNode(debugLabel: 'TvSideMenuFocus.menu', canRequestFocus: false, skipTraversal: true);
  final _pageNode = FocusNode(debugLabel: 'TvSideMenuFocus.page', canRequestFocus: false, skipTraversal: true);

  bool _isTv = false;

  /// The control of the page that was focused when focus moved to the menu.
  FocusNode? _lastPageFocus;

  @override
  void didUpdateWidget(TvSideMenuFocus oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selectedIndex != oldWidget.selectedIndex) {
      // Another page: the control belongs to the previous one.
      _lastPageFocus = null;
    }
  }

  @override
  void dispose() {
    _menuNode.dispose();
    _pageNode.dispose();
    super.dispose();
  }

  bool _isTowardsPage(LogicalKeyboardKey key) {
    return switch (Directionality.of(context)) {
      TextDirection.ltr => key == LogicalKeyboardKey.arrowRight,
      TextDirection.rtl => key == LogicalKeyboardKey.arrowLeft,
    };
  }

  bool _isTowardsMenu(LogicalKeyboardKey key) {
    return switch (Directionality.of(context)) {
      TextDirection.ltr => key == LogicalKeyboardKey.arrowLeft,
      TextDirection.rtl => key == LogicalKeyboardKey.arrowRight,
    };
  }

  KeyEventResult _onMenuKeyEvent(FocusNode node, KeyEvent event) {
    if (!_isTv || event is KeyUpEvent) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown) {
      return _moveInMenu(down: key == LogicalKeyboardKey.arrowDown);
    }
    if (!_isTowardsPage(key)) {
      return KeyEventResult.ignored;
    }

    final last = _lastPageFocus;
    if (last != null && last.canRequestFocus && _pageNode.traversalDescendants.contains(last)) {
      last.requestFocus();
      // The page may have scrolled since, such as with a mouse wheel. Each call only scrolls in one direction, if needed.
      final lastContext = last.context!;
      Scrollable.ensureVisible(lastContext, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart); // ignore: discarded_futures
      Scrollable.ensureVisible(lastContext, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd); // ignore: discarded_futures
      return KeyEventResult.handled;
    }

    final first = _firstVisible(_pageNode);
    if (first == null) {
      return KeyEventResult.ignored;
    }
    first.requestFocus();
    // It may be cut off at the top of a scrolled list.
    Scrollable.ensureVisible(first.context!, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart); // ignore: discarded_futures
    return KeyEventResult.handled;
  }

  KeyEventResult _onPageKeyEvent(FocusNode node, KeyEvent event) {
    if (!_isTv || event is KeyUpEvent || !_isTowardsMenu(event.logicalKey)) {
      return KeyEventResult.ignored;
    }

    final focused = FocusManager.instance.primaryFocus;
    if (focused == null || _hasNeighborTowardsMenu(focused)) {
      return KeyEventResult.ignored;
    }

    final items = _menuItems();
    if (widget.selectedIndex < 0 || widget.selectedIndex >= items.length) {
      return KeyEventResult.ignored;
    }
    _lastPageFocus = focused;
    items[widget.selectedIndex].requestFocus();
    return KeyEventResult.handled;
  }

  /// Moves to the menu item above or below, and stays on the first and last item:
  /// directional focus would otherwise continue from the last item into the page, such as onto the Send tab's Refresh button.
  KeyEventResult _moveInMenu({required bool down}) {
    final items = _menuItems();
    final index = items.indexWhere((item) => item.hasPrimaryFocus);
    if (index == -1) {
      return KeyEventResult.ignored;
    }
    final next = down ? index + 1 : index - 1;
    if (next >= 0 && next < items.length) {
      items[next].requestFocus();
    }
    return KeyEventResult.handled;
  }

  List<FocusNode> _menuItems() {
    return _menuNode.traversalDescendants.toList()..sort((a, b) => a.rect.top.compareTo(b.rect.top));
  }

  /// Whether the page has a control in the row of [focused] on the menu side, which directional focus would move to.
  /// Uses the same test as Flutter's directional focus: center beyond the edge of [focused], overlapping it vertically.
  bool _hasNeighborTowardsMenu(FocusNode focused) {
    final rect = focused.rect;
    final ltr = Directionality.of(context) == TextDirection.ltr;
    return _pageNode.traversalDescendants.any((node) {
      if (node == focused || node.rect.top >= rect.bottom || node.rect.bottom <= rect.top) {
        return false;
      }
      return ltr ? node.rect.center.dx <= rect.left : node.rect.center.dx >= rect.right;
    });
  }

  /// The visible control of [parent] that comes first in reading order: the topmost one, and of the controls overlapping it
  /// vertically, the one closest to the start side.
  FocusNode? _firstVisible(FocusNode parent) {
    final bounds = parent.rect;
    final visible = parent.traversalDescendants.where((node) => node.rect.overlaps(bounds)).toList();
    if (visible.isEmpty) {
      return null;
    }
    final top = visible.reduce((a, b) => b.rect.top < a.rect.top ? b : a);
    final ltr = Directionality.of(context) == TextDirection.ltr;
    return visible
        .where((node) => node.rect.top < top.rect.bottom)
        .reduce((a, b) => (ltr ? b.rect.left < a.rect.left : b.rect.right > a.rect.right) ? b : a);
  }

  @override
  Widget build(BuildContext context) {
    _isTv = context.watch(tvProvider);

    // The same tree off TV, so that switching between a phone and a wider layout keeps the state of the page.
    final menu = widget.menu;
    return Row(
      children: [
        if (menu != null)
          Focus(
            focusNode: _menuNode,
            onKeyEvent: _onMenuKeyEvent,
            child: menu,
          ),
        Expanded(
          child: Focus(
            focusNode: _pageNode,
            onKeyEvent: _onPageKeyEvent,
            child: widget.page,
          ),
        ),
      ],
    );
  }
}
