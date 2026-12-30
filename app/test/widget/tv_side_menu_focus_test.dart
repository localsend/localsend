import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_app/widget/tv_side_menu_focus.dart';
import 'package:refena_flutter/refena_flutter.dart';

void main() {
  late FocusNode first;
  late FocusNode second;
  late FocusNode third;
  late FocusNode bottom;
  late FocusNode bottomRight;

  setUp(() {
    first = FocusNode(debugLabel: 'first');
    second = FocusNode(debugLabel: 'second');
    third = FocusNode(debugLabel: 'third');
    bottom = FocusNode(debugLabel: 'bottom');
    bottomRight = FocusNode(debugLabel: 'bottomRight');
  });

  tearDown(() {
    for (final node in [first, second, third, bottom, bottomRight]) {
      node.dispose();
    }
  });

  Widget button(FocusNode node) => TextButton(focusNode: node, onPressed: () {}, child: Text(node.debugLabel!));

  /// Pumps a side menu with the Send item selected, next to a page shaped like the Send tab: a row of buttons at the top,
  /// then a bottom row whose first button is level with the Settings item, like "App".
  /// [page] replaces that page.
  Future<void> pumpMenu(WidgetTester tester, {required bool isTv, TextDirection direction = TextDirection.ltr, Widget? page}) async {
    await tester.pumpWidget(
      RefenaScope(
        overrides: [tvProvider.overrideWithValue(isTv)],
        child: MaterialApp(
          home: Directionality(
            textDirection: direction,
            child: Scaffold(
              body: TvSideMenuFocus(
                selectedIndex: 1,
                menu: NavigationRail(
                  selectedIndex: 1,
                  groupAlignment: -1,
                  destinations: const [
                    NavigationRailDestination(icon: Icon(Icons.wifi), label: Text('Receive')),
                    NavigationRailDestination(icon: Icon(Icons.send), label: Text('Send')),
                    NavigationRailDestination(icon: Icon(Icons.settings), label: Text('Settings')),
                  ],
                ),
                page:
                    page ??
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [button(first), button(second), button(third)]),
                        const SizedBox(height: 120),
                        Row(children: [button(bottom), button(bottomRight)]),
                      ],
                    ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The focus node of a menu item: the one of the ink well around its icon.
  FocusNode item(WidgetTester tester, IconData icon) => Focus.of(tester.element(find.byIcon(icon)));

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  Future<void> focus(WidgetTester tester, FocusNode node) async {
    node.requestFocus();
    await tester.pumpAndSettle();
  }

  testWidgets('Non-TV: Right and Left go to the closest control', (tester) async {
    // Documents the moves that TvSideMenuFocus exists for.
    await pumpMenu(tester, isTv: false);
    await focus(tester, item(tester, Icons.settings));

    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(bottom.hasPrimaryFocus, isTrue);

    await press(tester, LogicalKeyboardKey.arrowLeft);
    expect(item(tester, Icons.settings).hasPrimaryFocus, isTrue);
  });

  testWidgets('Non-TV: Down from the last menu item leaves the menu', (tester) async {
    // Documents the jump that TvSideMenuFocus exists for.
    await pumpMenu(tester, isTv: false);
    await focus(tester, item(tester, Icons.settings));

    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(bottom.hasPrimaryFocus, isTrue);
  });

  testWidgets('TV: Up and Down move through the menu and stop at its ends', (tester) async {
    await pumpMenu(tester, isTv: true);
    await focus(tester, item(tester, Icons.wifi));

    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(item(tester, Icons.wifi).hasPrimaryFocus, isTrue);

    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(item(tester, Icons.send).hasPrimaryFocus, isTrue);

    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(item(tester, Icons.settings).hasPrimaryFocus, isTrue);

    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(item(tester, Icons.settings).hasPrimaryFocus, isTrue);

    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(item(tester, Icons.send).hasPrimaryFocus, isTrue);
  });

  testWidgets('TV: Right from any menu item enters the page on its first control', (tester) async {
    await pumpMenu(tester, isTv: true);
    await focus(tester, item(tester, Icons.settings));

    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(first.hasPrimaryFocus, isTrue);
  });

  testWidgets('TV: Left with nothing to the left goes to the selected item, and Right returns', (tester) async {
    await pumpMenu(tester, isTv: true);
    await focus(tester, item(tester, Icons.wifi));
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(first.hasPrimaryFocus, isTrue);

    await press(tester, LogicalKeyboardKey.arrowLeft);
    expect(item(tester, Icons.send).hasPrimaryFocus, isTrue);

    await focus(tester, bottom);
    await press(tester, LogicalKeyboardKey.arrowLeft);
    expect(item(tester, Icons.send).hasPrimaryFocus, isTrue);

    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(bottom.hasPrimaryFocus, isTrue);
  });

  testWidgets('TV: Left with a control to the left stays in the page', (tester) async {
    await pumpMenu(tester, isTv: true);
    await focus(tester, third);

    await press(tester, LogicalKeyboardKey.arrowLeft);
    expect(second.hasPrimaryFocus, isTrue);

    await focus(tester, bottomRight);
    await press(tester, LogicalKeyboardKey.arrowLeft);
    expect(bottom.hasPrimaryFocus, isTrue);
  });

  testWidgets('TV: Left inside a horizontal PageView goes to the menu, not to an off-screen control of the page', (tester) async {
    // Like the home page's tabs: Flutter's directional focus prefers any control in the same horizontal Scrollable,
    // such as the Changelog button below the visible part of the Settings list.
    final offScreen = FocusNode(debugLabel: 'offScreen');
    addTearDown(offScreen.dispose);
    await pumpMenu(
      tester,
      isTv: true,
      page: PageView(
        physics: const NeverScrollableScrollPhysics(),
        children: [
          ListView(
            children: [
              Align(alignment: Alignment.centerRight, child: button(first)),
              const SizedBox(height: 700),
              Center(child: button(offScreen)),
            ],
          ),
        ],
      ),
    );
    await focus(tester, first);

    await press(tester, LogicalKeyboardKey.arrowLeft);
    expect(item(tester, Icons.send).hasPrimaryFocus, isTrue);
  });

  testWidgets('TV: Right reveals the restored control if the page scrolled while in the menu', (tester) async {
    // Like the Settings tab: a SingleChildScrollView keeps controls scrolled out of view attached.
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await pumpMenu(
      tester,
      isTv: true,
      page: SingleChildScrollView(
        controller: controller,
        child: Column(
          children: [
            const SizedBox(height: 800),
            button(first),
            const SizedBox(height: 1500),
          ],
        ),
      ),
    );

    void expectFirstVisible() {
      final viewport = tester.getRect(find.byType(SingleChildScrollView));
      expect(first.rect.top, greaterThanOrEqualTo(viewport.top));
      expect(first.rect.bottom, lessThanOrEqualTo(viewport.bottom));
    }

    for (final scrollTo in [0.0, controller.position.maxScrollExtent]) {
      controller.jumpTo(700);
      await focus(tester, first);
      await press(tester, LogicalKeyboardKey.arrowLeft);
      expect(item(tester, Icons.send).hasPrimaryFocus, isTrue);

      // Below the viewport, then above it.
      controller.jumpTo(scrollTo);
      await tester.pumpAndSettle();
      await press(tester, LogicalKeyboardKey.arrowRight);
      expect(first.hasPrimaryFocus, isTrue);
      expectFirstVisible();
    }
  });

  testWidgets('TV, right-to-left: Left enters the page and Right returns to the selected item', (tester) async {
    await pumpMenu(tester, isTv: true, direction: TextDirection.rtl);
    await focus(tester, item(tester, Icons.wifi));

    await press(tester, LogicalKeyboardKey.arrowLeft);
    expect(first.hasPrimaryFocus, isTrue);

    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(item(tester, Icons.send).hasPrimaryFocus, isTrue);
  });
}
