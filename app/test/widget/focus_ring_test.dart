import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/model/persistence/color_mode.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_app/widget/custom_checkbox.dart';
import 'package:localsend_app/widget/custom_dropdown_button.dart';
import 'package:localsend_app/widget/list_tile/custom_list_tile.dart';
import 'package:refena_flutter/refena_flutter.dart';

void main() {
  Future<void> pumpButtons(WidgetTester tester, {required ColorMode colorMode, required bool isTv}) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: getTheme(colorMode, Colors.teal, Brightness.light, null, isTv: isTv),
        home: Scaffold(
          body: Column(
            children: [
              ElevatedButton(autofocus: true, onPressed: () {}, child: const Text('elevated')),
              TextButton(onPressed: () {}, child: const Text('text')),
              FilledButton(onPressed: () {}, child: const Text('filled')),
              OutlinedButton(onPressed: () {}, child: const Text('outlined')),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  BorderSide side(WidgetTester tester, String label) {
    final button = find.ancestor(of: find.text(label), matching: find.bySubtype<ButtonStyleButton>());
    final material = tester.widget<Material>(find.descendant(of: button, matching: find.byType(Material)).first);
    return (material.shape! as OutlinedBorder).side;
  }

  for (final colorMode in [ColorMode.localsend, ColorMode.yaru]) {
    testWidgets('TV draws a ring around the focused button only ($colorMode)', (tester) async {
      await pumpButtons(tester, colorMode: colorMode, isTv: true);
      final outlinedSide = side(tester, 'outlined');

      expect(side(tester, 'elevated').width, 2);
      expect(side(tester, 'text').width, isNot(2));

      for (final label in ['text', 'filled', 'outlined']) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        expect(side(tester, label).width, 2, reason: label);
        expect(side(tester, 'elevated').width, isNot(2), reason: label);
      }

      // The outlined button gets its own border back once focus leaves.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(side(tester, 'outlined'), outlinedSide);
      expect(outlinedSide, isNot(BorderSide.none));
    });
  }

  testWidgets('Non-TV devices keep the default focus look', (tester) async {
    await pumpButtons(tester, colorMode: ColorMode.localsend, isTv: false);
    expect(side(tester, 'elevated'), BorderSide.none);
  });

  /// Pumps [body] and moves focus to the first focusable control.
  Future<void> pumpTv(WidgetTester tester, Widget body, {bool isTv = true, ThemeData? theme}) async {
    await tester.pumpWidget(
      RefenaScope(
        overrides: [tvProvider.overrideWithValue(isTv)],
        child: MaterialApp(
          theme: theme,
          home: Scaffold(body: body),
        ),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
  }

  Future<void> nextFocus(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
  }

  /// The sides of the focus rings inside [scope], in tree order.
  List<BorderSide> ringSides(WidgetTester tester, Finder scope) {
    final rings = find.descendant(
      of: scope,
      matching: find.byWidgetPredicate((widget) => widget is DecoratedBox && widget.decoration is ShapeDecoration),
    );
    return tester.widgetList<DecoratedBox>(rings).map((box) => ((box.decoration as ShapeDecoration).shape as OutlinedBorder).side).toList();
  }

  BorderSide? ringSide(WidgetTester tester, Finder scope) => ringSides(tester, scope).singleOrNull;

  BorderSide? tileSide(WidgetTester tester, String title) {
    return ringSide(tester, find.ancestor(of: find.text(title), matching: find.byType(CustomListTile)));
  }

  BorderSide? dropdownSide(WidgetTester tester, String value) {
    return ringSide(tester, find.ancestor(of: find.text(value), matching: find.byType(CustomDropdownButton<String>)));
  }

  Widget tiles() => Column(
    children: [
      for (final title in ['first', 'second']) CustomListTile(title: Text(title), subTitle: const Text(''), onTap: () {}),
    ],
  );

  testWidgets('TV draws a ring around the focused list tile only', (tester) async {
    await pumpTv(tester, tiles());
    expect(tileSide(tester, 'first')!.width, 2);
    expect(tileSide(tester, 'second'), BorderSide.none);

    await nextFocus(tester);
    expect(tileSide(tester, 'first'), BorderSide.none);
    expect(tileSide(tester, 'second')!.width, 2);
  });

  testWidgets('TV draws no tile ring while a button inside the tile has focus', (tester) async {
    await pumpTv(
      tester,
      CustomListTile(
        title: const Text('tile'),
        subTitle: const Text(''),
        trailing: IconButton(onPressed: () {}, icon: const Icon(Icons.info_outline)),
        onTap: () {},
      ),
      theme: getTheme(ColorMode.localsend, Colors.teal, Brightness.light, null, isTv: true),
    );
    expect(tileSide(tester, 'tile')!.width, 2);

    await nextFocus(tester);
    expect(tileSide(tester, 'tile'), BorderSide.none);
  });

  testWidgets('Non-TV list tiles have no ring', (tester) async {
    await pumpTv(tester, tiles(), isTv: false);
    expect(tileSide(tester, 'first'), isNull);
  });

  Widget dropdowns() => Column(
    children: [
      for (final value in ['first', 'second'])
        CustomDropdownButton<String>(
          value: value,
          items: [DropdownMenuItem(value: value, child: Text(value))],
          onChanged: (_) {},
        ),
    ],
  );

  testWidgets('TV draws a ring around the focused dropdown only', (tester) async {
    await pumpTv(tester, dropdowns());
    expect(dropdownSide(tester, 'first')!.width, 2);
    expect(dropdownSide(tester, 'second'), BorderSide.none);

    await nextFocus(tester);
    expect(dropdownSide(tester, 'first'), BorderSide.none);
    expect(dropdownSide(tester, 'second')!.width, 2);
  });

  testWidgets('Non-TV dropdowns have no ring', (tester) async {
    await pumpTv(tester, dropdowns(), isTv: false);
    expect(dropdownSide(tester, 'first'), isNull);
  });

  testWidgets('TV draws a ring around the focused checkbox only', (tester) async {
    await pumpTv(
      tester,
      Column(
        children: [
          CustomCheckbox(value: true, onChanged: (_) {}),
          CustomCheckbox(value: false, onChanged: (_) {}),
        ],
      ),
    );

    final rings = ringSides(tester, find.byType(Scaffold));
    expect(rings, hasLength(2));
    expect(rings[0].width, 2);
    expect(rings[1], BorderSide.none);
  });
}
