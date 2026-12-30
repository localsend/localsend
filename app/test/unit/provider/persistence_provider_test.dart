import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/util/shared_preferences/shared_preferences_file.dart';
import 'package:mockito/mockito.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:test/test.dart';

class _SupportDirectory extends PathProviderPlatform {
  final String directory;

  _SupportDirectory(this.directory);

  @override
  Future<String?> getApplicationSupportPath() async => directory;
}

class _FileStore extends Fake implements SharedPreferencesStorePlatform {
  final File file;

  _FileStore(this.file);

  @override
  Future<Map<String, Object>> getAll() async {
    if (!file.existsSync()) {
      return {};
    }
    return (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object>();
  }
}

class _UnreadableFile extends Fake implements File {
  final FileSystemException error;

  _UnreadableFile(this.error);

  @override
  String get path => error.path!;

  @override
  Uint8List readAsBytesSync() => throw error;
}

class _FailingStore extends Fake implements SharedPreferencesStorePlatform {
  final FileSystemException error;

  _FailingStore(this.error);

  @override
  Future<Map<String, Object>> getAll() async => throw error;
}

void main() {
  late Directory tempDir;
  late File settings;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('localsend_persistence_test_');
    settings = File(path.join(tempDir.path, 'shared_preferences.json'));
    final previousProvider = PathProviderPlatform.instance;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    PathProviderPlatform.instance = _SupportDirectory(tempDir.path);
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      PathProviderPlatform.instance = previousProvider;
      tempDir.deleteSync(recursive: true);
    });
  });

  test('retries the preferences read after removing malformed JSON', () async {
    settings.writeAsStringSync('{invalid json');
    final portable = File(path.join(tempDir.path, 'settings.json'))..writeAsStringSync('{}');

    expect(await readPreferences(_FileStore(settings)), isEmpty);
    expect(settings.existsSync(), isFalse);
    expect(portable.existsSync(), isTrue);
  });

  test('retries the preferences read after invalid UTF-8', () async {
    settings.writeAsBytesSync([0xff, 0xfe]);

    expect(await readPreferences(_FileStore(settings)), isEmpty);
    expect(settings.existsSync(), isFalse);
  });

  test('propagates file system errors without deleting readable settings', () async {
    settings.writeAsStringSync('{}');
    for (final error in [
      FileSystemException('Read failed', settings.path, const OSError('Access denied', 13)),
      FileSystemException('Read failed', settings.path),
    ]) {
      await expectLater(readPreferences(_FailingStore(error)), throwsA(same(error)));
      expect(settings.readAsStringSync(), '{}');
    }
  });

  test('preserves valid preferences in an unversioned profile', () async {
    settings.writeAsStringSync('{"flutter.ls_quick_save":"on"}');

    expect(await readPreferences(_FileStore(settings)), {'flutter.ls_quick_save': 'on'});
    expect(settings.existsSync(), isTrue);
  });

  group('Windows preferences', () {
    late File current;
    late File legacy;
    late SharedPreferencesStorePlatform previousStore;

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      current = File(path.join(tempDir.path, 'LocalSend', 'settings.json'));
      legacy = File(path.join(tempDir.path, 'org.localsend', 'localsend_app', 'shared_preferences.json'));
      previousStore = SharedPreferencesStorePlatform.instance;
      addTearDown(() {
        SharedPreferences.resetStatic();
        SharedPreferencesStorePlatform.instance = previousStore;
      });
    });

    Future<SharedPreferences> openSettings() async {
      final store = await selectWindowsStore(currentPath: current.path, legacyPath: legacy.path);
      SharedPreferencesStorePlatform.instance = store;
      await readPreferences(store);
      return SharedPreferences.getInstance();
    }

    test('recreates a corrupt current file on the first write', () async {
      current.createSync(recursive: true);
      current.writeAsStringSync('{invalid json');

      final prefs = await openSettings();
      expect(current.existsSync(), isFalse);
      expect(prefs.getKeys(), isEmpty);
      await prefs.setString('ls_alias', 'Desktop');
      expect(jsonDecode(current.readAsStringSync()), {'flutter.ls_alias': 'Desktop'});
    });

    test('discards invalid UTF-8 in the legacy file and preserves the current profile', () async {
      legacy.createSync(recursive: true);
      legacy.writeAsBytesSync([0xff, 0xfe]);
      current.createSync(recursive: true);
      current.writeAsStringSync('{"flutter.ls_alias":"Desktop"}');

      final prefs = await openSettings();
      expect(legacy.existsSync(), isFalse);
      expect(prefs.getString('ls_alias'), 'Desktop');
      expect(current.readAsStringSync(), '{"flutter.ls_alias":"Desktop"}');
    });

    test('keeps a valid legacy profile available for migration', () async {
      legacy.createSync(recursive: true);
      legacy.writeAsStringSync('{"flutter.ls_alias":"Legacy"}');

      final prefs = await openSettings();
      expect(prefs.getString('ls_alias'), 'Legacy');
      expect(legacy.existsSync(), isTrue);
      expect(current.existsSync(), isFalse);
    });

    test('a failed path lookup cannot hide a permission error', () async {
      current.createSync(recursive: true);
      current.writeAsStringSync('{"flutter.ls_alias":"Desktop"}');
      final error = FileSystemException('Read failed', current.path, const OSError('Access denied', 13));

      final read = IOOverrides.runZoned(
        () => readPreferences(SharedPreferencesFile(filePath: current.path)),
        fseGetTypeSync: (_, _) => FileSystemEntityType.notFound,
        createFile: (_) => _UnreadableFile(error),
      );

      await expectLater(read, throwsA(same(error)));
      expect(current.readAsStringSync(), '{"flutter.ls_alias":"Desktop"}');
    });

    test('propagates file access failures', () async {
      final blocked = Directory(current.path)..createSync(recursive: true);
      final store = SharedPreferencesFile(filePath: current.path);
      await expectLater(readPreferences(store), throwsA(isA<FileSystemException>()));
      expect(blocked.existsSync(), isTrue);
    });
  });

  test('a corrupt portable file leaves the native preferences intact', () async {
    settings.writeAsStringSync('{}');
    final portable = File(path.join(tempDir.path, 'settings.json'))..writeAsStringSync('{invalid json');
    final store = SharedPreferencesFile(filePath: portable.path);

    expect(await readPreferences(store), isEmpty);
    expect(portable.existsSync(), isFalse);
    expect(settings.existsSync(), isTrue);
  });
}
