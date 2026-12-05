import 'dart:async';

import 'package:flutter/foundation.dart';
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
    test('Should initialize from persistence and normalize duplicates', () {
      when(persistenceService.getSavedDestinations()).thenReturn([
        '/home/user/Downloads',
        r'C:\Users\alice\Documents',
        'C:/Users/alice/Documents/',
      ]);

      final service = ReduxNotifier.test(
        redux: SavedDestinationsService(persistenceService),
      );

      expect(service.state, ['/home/user/Downloads', 'C:/Users/alice/Documents']);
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

    test('Should ignore duplicate destination including Windows separator variants', () async {
      when(persistenceService.getSavedDestinations()).thenReturn([r'C:\Users\alice\Downloads']);
      final service = ReduxNotifier.test(
        redux: SavedDestinationsService(persistenceService),
      );

      await service.dispatchAsync(AddSavedDestinationAction('C:/Users/alice/Downloads'));

      expect(service.state, ['C:/Users/alice/Downloads']);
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
      when(persistenceService.getSavedDestinations()).thenReturn(['/home/user/Downloads', '/home/user/Photos']);
      final service = ReduxNotifier.test(
        redux: SavedDestinationsService(persistenceService),
      );

      await service.dispatchAsync(RemoveSavedDestinationAction('/home/user/Downloads'));

      expect(service.state, ['/home/user/Photos']);
      verify(persistenceService.setSavedDestinations(['/home/user/Photos'])).called(1);
    });

    test('Should ignore removing an unknown destination', () async {
      when(persistenceService.getSavedDestinations()).thenReturn(['/home/user/Downloads']);
      final service = ReduxNotifier.test(
        redux: SavedDestinationsService(persistenceService),
      );

      await service.dispatchAsync(RemoveSavedDestinationAction('/home/user/Other'));

      expect(service.state, ['/home/user/Downloads']);
      verifyNever(persistenceService.setSavedDestinations(any));
    });

    test('Should serialize concurrent removals without restoring deleted entries', () async {
      when(persistenceService.getSavedDestinations()).thenReturn(['/home/user/A', '/home/user/B']);
      final firstWrite = Completer<void>();
      final persistedSnapshots = <List<String>>[];

      when(persistenceService.setSavedDestinations(any)).thenAnswer((invocation) async {
        final list = List<String>.from(invocation.positionalArguments.first as List<String>);
        persistedSnapshots.add(list);
        if (persistedSnapshots.length == 1) {
          await firstWrite.future;
        }
      });

      final service = ReduxNotifier.test(
        redux: SavedDestinationsService(persistenceService),
      );

      final removeA = service.dispatchAsync(RemoveSavedDestinationAction('/home/user/A'));
      final removeB = service.dispatchAsync(RemoveSavedDestinationAction('/home/user/B'));

      firstWrite.complete();
      await Future.wait([removeA, removeB]);

      expect(service.state, isEmpty);
      expect(persistedSnapshots, [
        ['/home/user/B'],
        <String>[],
      ]);
    });

    test('Should propagate persistence failure without corrupting state or queue', () async {
      var failNext = true;
      when(persistenceService.setSavedDestinations(any)).thenAnswer((_) async {
        if (failNext) {
          throw StateError('Failed to persist saved destinations');
        }
      });

      final service = ReduxNotifier.test(
        redux: SavedDestinationsService(persistenceService),
      );

      await expectLater(
        service.dispatchAsync(AddSavedDestinationAction('/home/user/Downloads')),
        throwsStateError,
      );
      expect(service.state, isEmpty);

      // Subsequent retry succeeds after the failed write.
      failNext = false;
      await service.dispatchAsync(AddSavedDestinationAction('/home/user/Downloads'));
      expect(service.state, ['/home/user/Downloads']);
    });

    test('Should persist, restore, and remove macOS bookmarks on macOS only', () async {
      final persisted = <String>[];
      final removed = <String>[];
      final restored = <String>[];

      final redux = SavedDestinationsService(
        persistenceService,
        persistMacOsAccess: (path) async => persisted.add(path),
        removeMacOsAccess: (path) async => removed.add(path),
        restoreMacOsAccess: (path) async {
          restored.add(path);
          return true;
        },
      );
      final service = ReduxNotifier.test(redux: redux);

      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        await service.dispatchAsync(AddSavedDestinationAction('/Users/alice/Invoices'));
        expect(persisted, ['/Users/alice/Invoices']);

        final ok = await redux.restoreDestinationAccess('/Users/alice/Invoices');
        expect(ok, isTrue);
        expect(restored, ['/Users/alice/Invoices']);

        await service.dispatchAsync(RemoveSavedDestinationAction('/Users/alice/Invoices'));
        expect(removed, ['/Users/alice/Invoices']);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  group('formatSavedDestinationLabel', () {
    test('Returns folder basename for Unix paths', () {
      const paths = ['/home/user/Downloads', '/home/user/Pictures/'];
      expect(formatSavedDestinationLabel('/home/user/Downloads', paths), 'Downloads');
      expect(formatSavedDestinationLabel('/home/user/Pictures/', paths), 'Pictures');
    });

    test('Preserves backslashes in POSIX directory names', () {
      const paths = [r'/home/user/Tax\Invoices'];
      expect(formatSavedDestinationLabel(r'/home/user/Tax\Invoices', paths), r'Tax\Invoices');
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

    test('Handles Android SAF content URIs including colons in folder names', () {
      const simpleUri = 'content://com.android.externalstorage.documents/tree/primary%3ADocuments%2FInvoices';
      expect(formatSavedDestinationLabel(simpleUri, [simpleUri]), 'Invoices');

      const colonUri = 'content://com.android.externalstorage.documents/tree/primary%3ADocuments%2FInvoices%3A2026';
      expect(formatSavedDestinationLabel(colonUri, [colonUri]), 'Invoices:2026');
    });
  });
}
