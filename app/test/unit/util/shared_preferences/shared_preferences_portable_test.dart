import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:localsend_app/util/shared_preferences/shared_preferences_portable.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

void main() {
  test('should put settings.json next to the executable', () {
    expect(
      buildSettingsPath(
        executablePath: path.join('opt', 'localsend', 'localsend_app'),
        fallbackDirectory: () => fail('The fallback should not be used when the executable is known'),
      ),
      path.join('opt', 'localsend', 'settings.json'),
    );
  });

  test('should fall back to the working directory when the executable is unknown', () {
    // https://github.com/localsend/localsend/issues/3021
    expect(
      buildSettingsPath(
        executablePath: null,
        fallbackDirectory: () => path.join('home', 'user'),
      ),
      path.join('home', 'user', 'settings.json'),
    );
  });

  group('portable settings', () {
    late Directory directory;
    late File settings;
    late File marker;

    SharedPreferencesPortable? openStore() => SharedPreferencesPortable.tryCreate(executablePath: path.join(directory.path, 'localsend_app.exe'));

    setUp(() {
      directory = Directory.systemTemp.createTempSync('localsend_portable_');
      settings = File(path.join(directory.path, 'settings.json'));
      marker = File(path.join(directory.path, 'localsend.portable'));
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      directory.deleteSync(recursive: true);
    });

    test('a regular install does not create portable settings', () {
      expect(openStore(), isNull);
      expect(settings.existsSync(), isFalse);
    });

    test('a fresh Windows ZIP stores preferences next to the executable', () async {
      marker.createSync();
      final store = openStore()!;
      expect(await store.getAll(), isEmpty);
      await store.setValue('String', 'flutter.ls_alias', 'Desktop');
      expect(settings.existsSync(), isTrue);
      expect(await openStore()!.getAll(), {'flutter.ls_alias': 'Desktop'});
    });

    test('existing settings survive adding or replacing the marker', () async {
      settings.writeAsStringSync('{"flutter.ls_alias":"Laptop"}');
      expect(await openStore()!.getAll(), {'flutter.ls_alias': 'Laptop'});
      marker.createSync();
      expect(await openStore()!.getAll(), {'flutter.ls_alias': 'Laptop'});
    });

    test('a fresh Scoop install uses the persisted directory', () async {
      marker.createSync();
      Directory(settings.path).createSync();
      await openStore()!.setValue('String', 'flutter.ls_alias', 'Desktop');
      expect(await openStore()!.getAll(), {'flutter.ls_alias': 'Desktop'});
      expect(File(path.join(settings.path, 'settings.json')).existsSync(), isTrue);
    });

    test('falls back to regular settings if the portable file cannot be created', () {
      marker.createSync();
      // Block file creation even when the test runs with elevated privileges.
      Directory(path.join(settings.path, 'settings.json')).createSync(recursive: true);
      expect(openStore(), isNull);
    });

    test('other desktop platforms still require a settings file', () {
      marker.createSync();
      for (final platform in [TargetPlatform.linux, TargetPlatform.macOS]) {
        debugDefaultTargetPlatformOverride = platform;
        expect(openStore(), isNull);
        settings.createSync();
        expect(openStore(), isNotNull);
        settings.deleteSync();
      }
    });
  });
}
