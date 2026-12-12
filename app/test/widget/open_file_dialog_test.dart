import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/widget/dialogs/open_file_dialog.dart';
import 'package:localsend_isolates/model/file_type.dart';

void main() {
  testWidgets('the previous file dialog times out without closing the next transfer', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(navigatorKey: navigator, home: const Text('Home')));
    unawaited(OpenFileDialog.open(tester.element(find.text('Home')), filePath: 'file.txt', fileType: FileType.text, openGallery: false));
    await tester.pumpAndSettle();
    expect(find.byType(OpenFileDialog), findsOneWidget);

    unawaited(navigator.currentState!.push<void>(MaterialPageRoute(builder: (_) => const Text('Next transfer'))));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    expect(find.text('Next transfer'), findsOneWidget);
    expect(find.byType(OpenFileDialog, skipOffstage: false), findsNothing);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget);
  });
}
