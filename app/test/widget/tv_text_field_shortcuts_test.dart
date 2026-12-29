import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_app/widget/tv_text_field_shortcuts.dart';
import 'package:refena_flutter/refena_flutter.dart';

void main() {
  final above = FocusNode(debugLabel: 'above');
  final field = FocusNode(debugLabel: 'field');
  final below = FocusNode(debugLabel: 'below');
  tearDownAll(() {
    above.dispose();
    field.dispose();
    below.dispose();
  });

  /// Pumps a text field between two buttons, like a dialog with actions above and below its field, and focuses the field.
  Future<TextEditingController> pumpField(WidgetTester tester, {required bool isTv}) async {
    final controller = TextEditingController(text: 'Solid Raspberry');
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      RefenaScope(
        overrides: [tvProvider.overrideWithValue(isTv)],
        child: MaterialApp(
          builder: (context, child) => TvTextFieldShortcuts(child: child!),
          home: Scaffold(
            body: Column(
              children: [
                TextButton(focusNode: above, onPressed: () {}, child: const Text('above')),
                TextField(focusNode: field, controller: controller, autofocus: true),
                TextButton(focusNode: below, onPressed: () {}, child: const Text('below')),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(field.hasPrimaryFocus, isTrue);
    controller.selection = const TextSelection.collapsed(offset: 5);
    return controller;
  }

  testWidgets('TV: Up and Down leave the text field, Left and Right move the cursor', (tester) async {
    final controller = await pumpField(tester, isTv: true);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(field.hasPrimaryFocus, isTrue);
    expect(controller.selection.baseOffset, 6);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(below.hasPrimaryFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(field.hasPrimaryFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(above.hasPrimaryFocus, isTrue);
  });

  testWidgets('TV: Up and Down leave the IME in control until composition ends', (tester) async {
    final controller = await pumpField(tester, isTv: true);
    const marked = TextEditingValue(
      text: '你',
      selection: TextSelection.collapsed(offset: 1),
      composing: TextRange(start: 0, end: 1),
    );
    tester.testTextInput.updateEditingValue(marked);
    await tester.pump();

    for (final key in [LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.arrowUp]) {
      final handled = await tester.sendKeyDownEvent(key);
      try {
        expect(handled, isFalse);
        expect(await tester.sendKeyRepeatEvent(key), isFalse);
        await tester.pumpAndSettle();
        expect(field.hasPrimaryFocus, isTrue);
        expect(controller.value, marked);
      } finally {
        await tester.sendKeyUpEvent(key);
      }
    }

    tester.testTextInput.updateEditingValue(marked.copyWith(composing: TextRange.empty));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(below.hasPrimaryFocus, isTrue);
  });

  testWidgets('Non-TV: Up and Down stay in the text field', (tester) async {
    final controller = await pumpField(tester, isTv: false);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(field.hasPrimaryFocus, isTrue);
    expect(controller.selection.baseOffset, controller.text.length);
  });
}
