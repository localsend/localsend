import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_app/widget/tv_keep_vertical_focus.dart';
import 'package:refena_flutter/refena_flutter.dart';

void main() {
  final page = FocusNode(debugLabel: 'page');
  tearDownAll(page.dispose);

  /// Pumps a side menu next to a page whose only button is below the last menu item, like the Send tab's Refresh button.
  Future<void> pumpMenu(WidgetTester tester, {required bool isTv}) async {
    await tester.pumpWidget(
      RefenaScope(
        overrides: [tvProvider.overrideWithValue(isTv)],
        child: MaterialApp(
          home: Scaffold(
            body: Row(
              children: [
                TvKeepVerticalFocus(
                  child: NavigationRail(
                    selectedIndex: 0,
                    destinations: const [
                      NavigationRailDestination(icon: Icon(Icons.wifi), label: Text('Receive')),
                      NavigationRailDestination(icon: Icon(Icons.send), label: Text('Send')),
                      NavigationRailDestination(icon: Icon(Icons.settings), label: Text('Settings')),
                    ],
                  ),
                ),
                Expanded(
                  child: Align(
                    alignment: const Alignment(0, 0.8),
                    child: TextButton(focusNode: page, onPressed: () {}, child: const Text('Refresh')),
                  ),
                ),
              ],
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

  testWidgets('Non-TV: Down from the last menu item leaves the menu', (tester) async {
    // Documents the jump that TvKeepVerticalFocus exists for.
    await pumpMenu(tester, isTv: false);
    await focus(tester, item(tester, Icons.settings));

    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(page.hasPrimaryFocus, isTrue);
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

  testWidgets('TV: Right still leaves the menu', (tester) async {
    await pumpMenu(tester, isTv: true);
    await focus(tester, item(tester, Icons.settings));

    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(page.hasPrimaryFocus, isTrue);
  });
}
