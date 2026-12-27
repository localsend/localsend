import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_app/util/listening_port.dart';
import 'package:localsend_app/widget/dialogs/text_field_tv.dart';
import 'package:refena_flutter/refena_flutter.dart';

void main() {
  testWidgets('TV port rejects invalid confirmation and restores the last confirmed value on dismissal', (tester) async {
    String? saved;
    final controller = TextEditingController(text: '53317');
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      RefenaScope(
        overrides: [tvProvider.overrideWithValue(true)],
        child: MaterialApp(
          home: Scaffold(
            body: TextFieldTv(
              name: 'Port',
              controller: controller,
              onChanged: (value) => saved = value,
              validator: (s) => parseListeningPort(s ?? '') == null ? 'Invalid port' : null,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('53317'));
    await tester.pumpAndSettle();
    final field = find.byType(TextFormField);

    await tester.enterText(field, '0');
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ElevatedButton));
    await tester.pumpAndSettle();
    expect(find.text('Invalid port'), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(saved, isNull);
    expect(find.text('53317'), findsOneWidget);
    await tester.tap(find.text('53317'));
    await tester.pumpAndSettle();
    await tester.enterText(field, '443');
    await tester.tap(find.byType(ElevatedButton));
    await tester.pumpAndSettle();
    expect(saved, '443');
    expect(find.text('443'), findsOneWidget);
  });
}
