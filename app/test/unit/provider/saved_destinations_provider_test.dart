import 'package:localsend_app/provider/saved_destinations_provider.dart';
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:test/test.dart';

import '../../mocks.mocks.dart';

void main() {
  late MockPersistenceService persistenceService;

  setUp(() {
    persistenceService = MockPersistenceService();
    when(persistenceService.getSavedDestinations()).thenReturn([]);
  });

  group('SavedDestinationsService', () {
    test('Should initialize from persistence', () {
      when(persistenceService.getSavedDestinations()).thenReturn(['/home/user/Downloads', '/home/user/Documents']);

      final service = ReduxNotifier.test(
        redux: SavedDestinationsService(persistenceService),
      );

      expect(service.state, ['/home/user/Downloads', '/home/user/Documents']);
    });

    test('Should add a saved destination and persist', () async {
      final service = ReduxNotifier.test(
        redux: SavedDestinationsService(persistenceService),
      );

      expect(service.state, isEmpty);

      await service.dispatchAsync(AddSavedDestinationAction('/home/user/Downloads'));

      expect(service.state, ['/home/user/Downloads']);
      verify(persistenceService.setSavedDestinations(['/home/user/Downloads'])).called(1);
    });

    test('Should ignore duplicate destination', () async {
      final service = ReduxNotifier.test(
        redux: SavedDestinationsService(persistenceService),
        initialState: ['/home/user/Downloads'],
      );

      await service.dispatchAsync(AddSavedDestinationAction('/home/user/Downloads'));

      expect(service.state, ['/home/user/Downloads']);
      verifyNever(persistenceService.setSavedDestinations(any));
    });

    test('Should ignore empty destination', () async {
      final service = ReduxNotifier.test(
        redux: SavedDestinationsService(persistenceService),
      );

      await service.dispatchAsync(AddSavedDestinationAction(''));

      expect(service.state, isEmpty);
      verifyNever(persistenceService.setSavedDestinations(any));
    });

    test('Should remove an existing destination and persist', () async {
      final service = ReduxNotifier.test(
        redux: SavedDestinationsService(persistenceService),
        initialState: ['/home/user/Downloads', '/home/user/Photos'],
      );

      await service.dispatchAsync(RemoveSavedDestinationAction('/home/user/Downloads'));

      expect(service.state, ['/home/user/Photos']);
      verify(persistenceService.setSavedDestinations(['/home/user/Photos'])).called(1);
    });

    test('Should ignore removing an unknown destination', () async {
      final service = ReduxNotifier.test(
        redux: SavedDestinationsService(persistenceService),
        initialState: ['/home/user/Downloads'],
      );

      await service.dispatchAsync(RemoveSavedDestinationAction('/home/user/Other'));

      expect(service.state, ['/home/user/Downloads']);
      verifyNever(persistenceService.setSavedDestinations(any));
    });
  });

  group('formatSavedDestinationLabel', () {
    test('Returns folder basename for Unix paths', () {
      const paths = ['/home/user/Downloads', '/home/user/Pictures/'];
      expect(formatSavedDestinationLabel('/home/user/Downloads', paths), 'Downloads');
      expect(formatSavedDestinationLabel('/home/user/Pictures/', paths), 'Pictures');
    });

    test('Returns folder basename for Windows paths', () {
      const paths = [r'C:\Users\alice\Downloads', r'D:\Projects\Invoices\'];
      expect(formatSavedDestinationLabel(r'C:\Users\alice\Downloads', paths), 'Downloads');
      expect(formatSavedDestinationLabel(r'D:\Projects\Invoices\', paths), 'Invoices');
    });

    test('Falls back to full path for root directories', () {
      expect(formatSavedDestinationLabel('/', ['/']), '/');
      expect(formatSavedDestinationLabel(r'C:\', [r'C:\']), r'C:\');
    });

    test('Disambiguates duplicate folder names using parent segment', () {
      const paths = ['/home/user/work/docs', '/home/user/personal/docs'];
      expect(formatSavedDestinationLabel('/home/user/work/docs', paths), 'work/docs');
      expect(formatSavedDestinationLabel('/home/user/personal/docs', paths), 'personal/docs');
    });

    test('Falls back to full path when parent and name still collide', () {
      const paths = ['/mnt/a/work/docs', '/mnt/b/work/docs'];
      expect(formatSavedDestinationLabel('/mnt/a/work/docs', paths), '/mnt/a/work/docs');
      expect(formatSavedDestinationLabel('/mnt/b/work/docs', paths), '/mnt/b/work/docs');
    });

    test('Handles Android SAF content URIs cleanly', () {
      const uri = 'content://com.android.externalstorage.documents/tree/primary%3ADocuments%2FInvoices';
      expect(formatSavedDestinationLabel(uri, [uri]), 'Invoices');
    });
  });
}
