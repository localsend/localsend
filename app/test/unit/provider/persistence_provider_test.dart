import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/util/shared_preferences/shared_preferences_file.dart';
import 'package:mockito/mockito.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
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

  test('a corrupt portable file leaves the native preferences intact', () async {
    settings.writeAsStringSync('{}');
    final portable = File(path.join(tempDir.path, 'settings.json'))..writeAsStringSync('{invalid json');
    final store = SharedPreferencesFile(filePath: portable.path);

    expect(await readPreferences(store), isEmpty);
    expect(settings.existsSync(), isTrue);
  });
}
