import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/util/shared_preferences/shared_preferences_file.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('localsend_prefs_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('returns empty map without creating file when missing', () async {
    final filePath = path.join(tempDir.path, 'nested', 'shared_preferences.json');
    final store = SharedPreferencesFile(filePath: filePath);

    expect(await store.getAll(), isEmpty);
    expect(File(filePath).existsSync(), isFalse);
  });

  test('persists setValue, remove, and clear across instances without leaving tmp files', () async {
    final filePath = path.join(tempDir.path, 'nested', 'shared_preferences.json');
    final store = SharedPreferencesFile(filePath: filePath);

    await store.setValue('Int', 'flutter.ls_version', 4);
    await store.setValue('String', 'flutter.ls_alias', 'Test Device');
    await store.setValue('Bool', 'flutter.ls_https', true);
    await store.setValue('StringList', 'flutter.ls_receive_history', ['entry1', 'entry2']);

    expect(File('$filePath.tmp').existsSync(), isFalse);

    final reloaded = SharedPreferencesFile(filePath: filePath);
    expect(await reloaded.getAll(), {
      'flutter.ls_version': 4,
      'flutter.ls_alias': 'Test Device',
      'flutter.ls_https': true,
      'flutter.ls_receive_history': ['entry1', 'entry2'],
    });

    await store.remove('flutter.ls_https');
    expect(await store.getAll(), isNot(contains('flutter.ls_https')));
    expect(await SharedPreferencesFile(filePath: filePath).getAll(), isNot(contains('flutter.ls_https')));

    await store.clear();
    expect(await store.getAll(), isEmpty);
    await store.setValue('Int', 'flutter.ls_version', 4);
    expect(await SharedPreferencesFile(filePath: filePath).getAll(), {'flutter.ls_version': 4});
  });

  test('getAll returns a defensive copy', () async {
    final filePath = path.join(tempDir.path, 'shared_preferences.json');
    final store = SharedPreferencesFile(filePath: filePath);
    await store.setValue('String', 'flutter.ls_alias', 'Original');

    final copy = await store.getAll();
    copy['flutter.ls_alias'] = 'Mutated';

    expect((await store.getAll())['flutter.ls_alias'], 'Original');
  });

  test('treats empty or whitespace-only files as empty without backing up', () async {
    final filePath = path.join(tempDir.path, 'settings.json');
    File(filePath).writeAsStringSync('');

    final emptyStore = SharedPreferencesFile(filePath: filePath);
    expect(await emptyStore.getAll(), isEmpty);
    expect(File('$filePath.corrupted').existsSync(), isFalse);

    File(filePath).writeAsStringSync('  \n\t  ');
    final whitespaceStore = SharedPreferencesFile(filePath: filePath);
    expect(await whitespaceStore.getAll(), isEmpty);
    expect(File('$filePath.corrupted').existsSync(), isFalse);
  });

  test('recovers from truncated JSON by backing up the broken file', () async {
    final filePath = path.join(tempDir.path, 'shared_preferences.json');
    final payload = json.encode({
      'flutter.ls_version': 4,
      'flutter.ls_alias': 'Test Device',
      'flutter.ls_receive_history': List.generate(40, (i) => '{"id":"$i","fileName":"IMG_$i.HEIC","payload":"${'a' * 200}"}'),
    });
    final truncated = payload.substring(0, 8192);
    File(filePath).writeAsStringSync(truncated);

    final store = SharedPreferencesFile(filePath: filePath);
    expect(await store.getAll(), isEmpty);

    final backupFile = File('$filePath.corrupted');
    expect(backupFile.existsSync(), isTrue);
    expect(backupFile.readAsStringSync(), truncated);

    await store.setValue('Int', 'flutter.ls_version', 4);
    expect(await SharedPreferencesFile(filePath: filePath).getAll(), {'flutter.ls_version': 4});
  });

  test('recovers from non-UTF-8, NUL-filled, and non-object JSON files', () async {
    final cases = <String, List<int>>{
      'invalid-utf8': [0xFF, 0xFE, 0x00, 0x01],
      'nul-bytes': List.filled(64, 0),
      'json-array': utf8.encode('[1, 2, 3]'),
    };

    for (final entry in cases.entries) {
      final filePath = path.join(tempDir.path, '${entry.key}.json');
      File(filePath).writeAsBytesSync(entry.value);

      final store = SharedPreferencesFile(filePath: filePath);
      expect(await store.getAll(), isEmpty, reason: entry.key);
      expect(File('$filePath.corrupted').readAsBytesSync(), entry.value, reason: entry.key);
    }
  });

  test('preserves existing file and cache when staging write fails', () async {
    final filePath = path.join(tempDir.path, 'shared_preferences.json');
    final store = SharedPreferencesFile(filePath: filePath);
    await store.setValue('String', 'flutter.ls_alias', 'Intact');

    // Blocking the sibling .tmp path with a directory forces writeAsStringSync to fail.
    Directory('$filePath.tmp').createSync();

    expect(
      () => store.setValue('String', 'flutter.ls_alias', 'New'),
      throwsA(isA<FileSystemException>()),
    );

    expect((await store.getAll())['flutter.ls_alias'], 'Intact');
    expect(json.decode(File(filePath).readAsStringSync()), {'flutter.ls_alias': 'Intact'});
  });

  test('works end-to-end with SharedPreferences including string lists after reload', () async {
    final originalStore = SharedPreferencesStorePlatform.instance;
    addTearDown(() => SharedPreferencesStorePlatform.instance = originalStore);

    final filePath = path.join(tempDir.path, 'shared_preferences.json');
    File(filePath).writeAsStringSync(
      json.encode({
        'flutter.ls_version': 4,
        'flutter.ls_alias': 'Existing Device',
        'flutter.ls_receive_history': ['{"id":"1"}', '{"id":"2"}'],
      }),
    );

    SharedPreferencesStorePlatform.instance = SharedPreferencesFile(filePath: filePath);
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();

    expect(prefs.getInt('ls_version'), 4);
    expect(prefs.getString('ls_alias'), 'Existing Device');
    expect(prefs.getStringList('ls_receive_history'), ['{"id":"1"}', '{"id":"2"}']);

    await prefs.setStringList('ls_receive_history', ['{"id":"3"}']);
    await prefs.setBool('ls_https', true);

    SharedPreferencesStorePlatform.instance = SharedPreferencesFile(filePath: filePath);
    await prefs.reload();

    expect(prefs.getStringList('ls_receive_history'), ['{"id":"3"}']);
    expect(prefs.getBool('ls_https'), isTrue);
  });

  test(
    'sets 0600 on new files and preserves existing POSIX mode',
    () async {
      final filePath = path.join(tempDir.path, 'prefs.json');
      final store = SharedPreferencesFile(filePath: filePath);
      await store.setValue('String', 'flutter.ls_alias', 'New');
      expect(File(filePath).statSync().mode & 0x1FF, 0x180);

      Process.runSync('chmod', ['0640', filePath]);
      await store.setValue('String', 'flutter.ls_alias', 'Updated');
      expect(File(filePath).statSync().mode & 0x1FF, 0x1A0);
    },
    skip: !(Platform.isLinux || Platform.isMacOS),
  );

  test(
    'does not overwrite an unreadable file',
    () async {
      if (Process.runSync('id', ['-u']).stdout.toString().trim() == '0') {
        markTestSkipped('Requires non-root user');
        return;
      }

      final filePath = path.join(tempDir.path, 'unreadable.json');
      File(filePath).writeAsStringSync('{"flutter.ls_alias":"Keep"}');
      Process.runSync('chmod', ['0000', filePath]);
      addTearDown(() => Process.runSync('chmod', ['0600', filePath]));

      final store = SharedPreferencesFile(filePath: filePath);
      await expectLater(store.getAll(), throwsA(isA<FileSystemException>()));
      expect(() => store.setValue('String', 'flutter.ls_alias', 'New'), throwsA(isA<FileSystemException>()));
      expect(() => store.clear(), throwsA(isA<FileSystemException>()));

      Process.runSync('chmod', ['0600', filePath]);
      expect(File(filePath).readAsStringSync(), '{"flutter.ls_alias":"Keep"}');
    },
    skip: !(Platform.isLinux || Platform.isMacOS),
  );
}
