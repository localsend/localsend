import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/model/persistence/receive_history_entry.dart';
import 'package:localsend_app/pages/receive_history_page.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:system_date_time_format/system_date_time_format.dart';

import '../mocks.mocks.dart';

void main() {
  testWidgets('Should only lay out the start of a long message', (tester) async {
    final persistence = MockPersistenceService();
    when(persistence.getReceiveHistory()).thenReturn([
      ReceiveHistoryEntry(
        id: '1',
        fileName: '👋🏽' * 1000,
        fileType: FileType.text,
        path: null,
        savedToGallery: false,
        isMessage: true,
        fileSize: 8000,
        senderAlias: 'Sender',
        timestamp: DateTime.utc(2026),
      ),
    ]);

    await tester.pumpWidget(
      RefenaScope(
        overrides: [
          persistenceProvider.overrideWithValue(persistence),
          tvProvider.overrideWithValue(false),
        ],
        child: SDTFScope(
          child: MaterialApp(
            theme: ThemeData(inputDecorationTheme: const InputDecorationTheme(fillColor: Colors.grey)),
            home: const ReceiveHistoryPage(),
          ),
        ),
      ),
    );

    expect(find.text('👋🏽' * 256), findsOneWidget);
  });
}
