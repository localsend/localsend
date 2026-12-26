@TestOn('windows')
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/widget/received_item_copy.dart';
import 'package:localsend_isolates/model/file_type.dart';

class _Rows extends StatefulWidget {
  const _Rows();

  @override
  State<_Rows> createState() => _RowsState();
}

class _RowsState extends State<_Rows> with ReceivedItemCopy<_Rows> {
  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        copyableRow(
          id: 'saved',
          fileName: 'saved.txt',
          fileType: FileType.text,
          filePath: r'C:\Downloads\saved.txt',
          onTap: null,
          child: const Text('saved.txt'),
        ),
        copyableRow(
          id: 'pending',
          fileName: 'pending.txt',
          fileType: FileType.text,
          filePath: null,
          onTap: null,
          child: const Text('pending.txt'),
        ),
        copyableRow(
          id: 'message',
          fileName: 'hello from the phone',
          fileType: FileType.text,
          filePath: null,
          isMessage: true,
          onTap: null,
          child: const Text('message'),
        ),
      ],
    );
  }
}

void main() {
  testWidgets('shows a copy button only for saved files and messages', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: _Rows())));

    expect(find.widgetWithText(TextButton, 'Copy'), findsNWidgets(2));
    expect(find.ancestor(of: find.text('pending.txt'), matching: find.byType(TextButton)), findsNothing);
  });

  testWidgets('copies a message as text and shows feedback', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: _Rows())));
    await tester.tap(find.widgetWithText(TextButton, 'Copy').last);
    await tester.pump();
    await tester.pump();

    expect(copied, 'hello from the phone');
    expect(find.widgetWithText(TextButton, 'Copied'), findsOneWidget);

    // The feedback clears itself.
    await tester.pump(const Duration(seconds: 3));
    expect(find.widgetWithText(TextButton, 'Copied'), findsNothing);
  });
}
