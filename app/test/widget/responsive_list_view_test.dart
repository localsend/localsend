import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/widget/responsive_list_view.dart';

void main() {
  late int taps;

  Widget item(int index) => SizedBox(
    height: 200,
    child: TextButton(onPressed: () => taps++, child: Text('item $index')),
  );

  final lists = {
    'children': () => ResponsiveListView(padding: EdgeInsets.zero, children: List.generate(20, item)),
    'builder': () => ResponsiveListView.builder(padding: EdgeInsets.zero, itemCount: 20, itemBuilder: (_, index) => item(index)),
  };

  Future<ScrollPosition> pump(WidgetTester tester, Widget list) async {
    taps = 0;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: list)));
    return tester.state<ScrollableState>(find.byType(Scrollable).first).position;
  }

  // Flutter reports touches on macOS as mouse events.
  for (final MapEntry(key: name, value: list) in lists.entries) {
    testWidgets('a finger scrolls the list on macOS ($name)', variant: TargetPlatformVariant.only(TargetPlatform.macOS), (tester) async {
      final position = await pump(tester, list());

      await tester.drag(find.text('item 1'), const Offset(0, -200), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();

      expect(position.pixels, greaterThan(100));
      expect(taps, 0);
    });
  }

  testWidgets('a second flick is not ignored while the list is still moving on macOS', variant: TargetPlatformVariant.only(TargetPlatform.macOS), (
    tester,
  ) async {
    final position = await pump(tester, lists['children']!());

    await tester.flingFrom(const Offset(400, 400), const Offset(0, -200), 1000, deviceKind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 50));
    expect(position.isScrollingNotifier.value, true);

    final before = position.pixels;
    await tester.dragFrom(const Offset(400, 300), const Offset(0, 250), kind: PointerDeviceKind.mouse);
    expect(position.pixels, lessThan(before));
    await tester.pumpAndSettle();
  });

  testWidgets('a small movement after a pause does not fling the list on macOS', variant: TargetPlatformVariant.only(TargetPlatform.macOS), (
    tester,
  ) async {
    final position = await pump(tester, lists['children']!());
    final gesture = await tester.startGesture(const Offset(400, 400), kind: PointerDeviceKind.mouse);
    await gesture.moveBy(const Offset(0, -40), timeStamp: const Duration(milliseconds: 8));
    await gesture.moveBy(const Offset(0, -80), timeStamp: const Duration(milliseconds: 16));
    expect(position.pixels, greaterThan(0));

    for (final ms in [116, 124, 132]) {
      await gesture.moveBy(const Offset(0, -3), timeStamp: Duration(milliseconds: ms));
    }
    final beforeRelease = position.pixels;
    await gesture.up(timeStamp: const Duration(milliseconds: 132));
    await tester.pumpAndSettle();

    expect(position.pixels, beforeRelease);
  });

  testWidgets('pressing and holding stops a moving list on macOS', variant: TargetPlatformVariant.only(TargetPlatform.macOS), (tester) async {
    final position = await pump(tester, lists['children']!());

    await tester.flingFrom(const Offset(400, 400), const Offset(0, -200), 1000, deviceKind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 50));
    expect(position.isScrollingNotifier.value, true);

    final before = position.pixels;
    final gesture = await tester.startGesture(const Offset(400, 300), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 200));
    expect(position.pixels, before);
    expect(position.isScrollingNotifier.value, false);

    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('an unsteady click still presses the button on macOS', variant: TargetPlatformVariant.only(TargetPlatform.macOS), (tester) async {
    final position = await pump(tester, lists['children']!());

    await tester.drag(find.text('item 1'), const Offset(0, -10), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();

    expect(position.pixels, 0);
    expect(taps, 1);
  });

  testWidgets('a mouse still selects text on macOS', variant: TargetPlatformVariant.only(TargetPlatform.macOS), (tester) async {
    String? selected;
    const text = 'one\ntwo\nthree\nfour\nfive\nsix\nseven\neight';
    final position = await pump(
      tester,
      ResponsiveListView(
        padding: EdgeInsets.zero,
        children: [
          SelectableText(text, onSelectionChanged: (selection, _) => selected = selection.textInside(text)),
          ...List.generate(20, item),
        ],
      ),
    );

    final start = tester.getTopLeft(find.byType(SelectableText)) + const Offset(1, 5);
    await tester.dragFrom(start, const Offset(0, 100), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();

    expect(position.pixels, 0);
    expect(selected, startsWith('one\ntwo\n'));
  });

  testWidgets('a mouse does not drag the list on Windows', variant: TargetPlatformVariant.only(TargetPlatform.windows), (tester) async {
    final position = await pump(tester, lists['children']!());

    await tester.drag(find.text('item 1'), const Offset(0, -200), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();

    expect(position.pixels, 0);
  });
}
