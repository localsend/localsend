import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/widget/dialogs/file_name_input_dialog.dart';

void main() {
  testWidgets('rename field remains reachable with large text and the keyboard open', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 693);
    addTearDown(tester.view.reset);

    const name = 'clipboard_2026-01-01_12-34.png';
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.iOS),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)),
          child: child!,
        ),
        home: const Scaffold(),
      ),
    );
    final result = showDialog<String>(
      context: tester.element(find.byType(Scaffold)),
      builder: (_) => const FileNameInputDialog(originalName: name, initialName: name),
    );
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 351);
    await tester.pumpAndSettle();

    final field = find.byType(TextFormField);
    expect(tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus, isTrue);
    expect(field.hitTestable(), findsOneWidget);
    expect(tester.getBottomRight(field).dy, lessThanOrEqualTo(tester.view.physicalSize.height - tester.view.viewInsets.bottom));
    expect(find.byType(ElevatedButton).hitTestable(), findsOneWidget);
    expect(find.byType(TextButton).hitTestable(), findsOneWidget);
    await tester.tap(find.byType(TextButton));
    await tester.pumpAndSettle();
    expect(await result, isNull);
  });
}
