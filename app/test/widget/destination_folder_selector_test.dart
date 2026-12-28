import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/pages/tabs/settings_tab.dart';

void main() {
  Widget buildSubject({
    required String? destination,
    required Future<String?> Function() onPickDirectory,
    required Future<void> Function(String?) onDestinationChanged,
    Future<void> Function(String)? onPersistAccess,
    Future<void> Function()? onRemoveAccess,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 150,
            child: DestinationFolderSelector(
              destination: destination,
              defaultLabel: 'Downloads',
              onPickDirectory: onPickDirectory,
              onDestinationChanged: onDestinationChanged,
              onPersistAccess: onPersistAccess,
              onRemoveAccess: onRemoveAccess,
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('keeps custom destination when directory picker is cancelled', (tester) async {
    var pickCalls = 0;
    var destinationChangedCalls = 0;
    var removeAccessCalls = 0;

    await tester.pumpWidget(
      buildSubject(
        destination: '/Users/test/Desktop',
        onPickDirectory: () async {
          pickCalls++;
          return null;
        },
        onDestinationChanged: (_) async {
          destinationChangedCalls++;
        },
        onRemoveAccess: () async {
          removeAccessCalls++;
        },
      ),
    );

    await tester.tap(find.byType(TextButton));
    await tester.pumpAndSettle();

    expect(pickCalls, 1);
    expect(destinationChangedCalls, 0);
    expect(removeAccessCalls, 0);
    expect(find.text('/Users/test/Desktop'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('updates custom destination and persists access when new folder is picked', (tester) async {
    String? savedDestination;
    String? persistedPath;

    await tester.pumpWidget(
      buildSubject(
        destination: '/Users/test/Desktop',
        onPickDirectory: () async => '/Users/test/Projects',
        onDestinationChanged: (value) async {
          savedDestination = value;
        },
        onPersistAccess: (path) async {
          persistedPath = path;
        },
      ),
    );

    await tester.tap(find.byType(TextButton));
    await tester.pumpAndSettle();

    expect(persistedPath, '/Users/test/Projects');
    expect(savedDestination, '/Users/test/Projects');
    expect(tester.takeException(), isNull);
  });

  testWidgets('explicit reset icon resets destination to default and removes access', (tester) async {
    String? savedDestination = '/Users/test/Desktop';
    var removeAccessCalls = 0;

    await tester.pumpWidget(
      buildSubject(
        destination: '/Users/test/Desktop',
        onPickDirectory: () async => fail('picker should not open on reset'),
        onDestinationChanged: (value) async {
          savedDestination = value;
        },
        onRemoveAccess: () async {
          removeAccessCalls++;
        },
      ),
    );

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();

    expect(savedDestination, isNull);
    expect(removeAccessCalls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hides reset icon when using default destination', (tester) async {
    await tester.pumpWidget(
      buildSubject(
        destination: null,
        onPickDirectory: () async => null,
        onDestinationChanged: (_) async {},
      ),
    );

    expect(find.text('Downloads'), findsOneWidget);
    expect(find.byIcon(Icons.close), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
