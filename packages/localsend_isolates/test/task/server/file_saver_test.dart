import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_isolates/rust/frb_generated.dart';
import 'package:localsend_isolates/src/task/server/file_saver.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempDir;

  setUpAll(() {
    RustLib.initMock(api: _MockRustLibApi());
  });

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('file_saver_test');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  Future<String> digest(String parentDirectory, String fileName, [SaveDirectories? directories]) async {
    final (path, _, _) = await digestFilePathAndPrepareDirectory(
      parentDirectory: parentDirectory,
      fileName: fileName,
      directories: directories ?? SaveDirectories(),
    );
    return path;
  }

  test('creates the destination directory when it does not exist', () async {
    final destination = p.join(tempDir.path, 'gone');
    final path = await digest(destination, 'file.txt');

    expect(Directory(destination).existsSync(), isTrue);
    expect(path, p.join(destination, 'file.txt'));
  });

  test('creates the sub-directories of a folder transfer', () async {
    final path = await digest(tempDir.path, p.join('outer', 'inner', 'file.txt'));

    expect(Directory(p.join(tempDir.path, 'outer', 'inner')).existsSync(), isTrue);
    expect(path, p.join(tempDir.path, 'outer', 'inner', 'file.txt'));
  });

  test('keeps an existing directory and its content', () async {
    File(p.join(tempDir.path, 'file.txt')).writeAsStringSync('hello');

    final path = await digest(tempDir.path, 'file.txt');

    expect(path, p.join(tempDir.path, 'file (2).txt'));
    expect(File(p.join(tempDir.path, 'file.txt')).readAsStringSync(), 'hello');
  });

  test('reserves names before concurrent uploads start writing', () async {
    final directories = SaveDirectories();
    final name = p.join('outer', 'inner', 'file.txt');
    final paths = await Future.wait([digest(tempDir.path, name, directories), digest(tempDir.path, name, directories)]);
    expect(paths, unorderedEquals([p.join(tempDir.path, name), p.join(tempDir.path, 'outer', 'inner', 'file (2).txt')]));
  });

  test('reserves one name for concurrent uploads that differ only in case where the file system ignores case', () async {
    final directories = SaveDirectories();
    final paths = await Future.wait([digest(tempDir.path, 'Photo.jpg', directories), digest(tempDir.path, 'photo.jpg', directories)]);
    final names = paths.map(p.basename).toList();
    if (Platform.isMacOS || Platform.isWindows || Platform.isAndroid) {
      expect(names.map((name) => name.toLowerCase()), unorderedEquals(['photo.jpg', 'photo (2).jpg']));
    } else {
      expect(names, ['Photo.jpg', 'photo.jpg']);
    }
  });

  test('preserves a file added to a newly created folder between uploads', () async {
    final directories = SaveDirectories();
    await digest(tempDir.path, p.join('outer', 'first.txt'), directories);
    final external = File(p.join(tempDir.path, 'outer', 'second.txt'))..writeAsStringSync('keep');
    final path = await digest(tempDir.path, p.join('outer', 'second.txt'), directories);

    expect(path, p.join(tempDir.path, 'outer', 'second (2).txt'));
    expect(external.readAsStringSync(), 'keep');
  });

  test('does not name a file like a folder the session created', () async {
    final directories = SaveDirectories();
    await digest(tempDir.path, p.join('outer', 'inner', 'file.txt'), directories);

    final path = await digest(tempDir.path, p.join('outer', 'inner'), directories);

    expect(path, p.join(tempDir.path, 'outer', 'inner (2)'));
  });

  test('asks the file system in a folder that existed before the session', () async {
    final directories = SaveDirectories();
    Directory(p.join(tempDir.path, 'outer')).createSync();
    File(p.join(tempDir.path, 'outer', 'file.txt')).writeAsStringSync('hello');

    final path = await digest(tempDir.path, p.join('outer', 'file.txt'), directories);
    final nested = await digest(tempDir.path, p.join('outer', 'new', 'file.txt'), directories);

    expect(path, p.join(tempDir.path, 'outer', 'file (2).txt'));
    expect(nested, p.join(tempDir.path, 'outer', 'new', 'file.txt'));
  });

  test('scans only the outermost new folder below an existing directory', () async {
    final directories = SaveDirectories(trackScanFolders: true);
    final existing = Directory(p.join(tempDir.path, 'existing'))..createSync();
    final root = p.join(existing.path, 'new');
    final first = await digest(tempDir.path, p.join('existing', 'new', 'a', 'one'), directories);
    final second = await digest(tempDir.path, p.join('existing', 'new', 'b', 'two'), directories);
    final other = await digest(tempDir.path, p.join('existing', 'three'), directories);

    expect(directories.scanFolderFor(first), root);
    expect(directories.scanFolderFor(second), root);
    expect(directories.scanFolderFor(other), isNull);
  });

  test('uses per-file scans when folder scanning is disabled', () async {
    final directories = SaveDirectories();
    final path = await digest(tempDir.path, p.join('new', 'file'), directories);
    expect(directories.scanFolderFor(path), isNull);
  });

  test('still rejects path traversal', () async {
    await expectLater(
      digest(tempDir.path, p.join('..', 'escaped', 'file.txt')),
      throwsA('Path traversal detected'),
    );
  });

  test('saves under an alternative name when a directory occupies the incoming name', () async {
    final existingDirectory = Directory(p.join(tempDir.path, 'file.txt'))..createSync();
    final existingContent = File(p.join(existingDirectory.path, 'keep.txt'))..writeAsStringSync('keep');
    final existingFile = File(p.join(tempDir.path, 'file (2).txt'))..writeAsStringSync('existing');

    final path = await digest(tempDir.path, 'file.txt');
    await File(path).writeAsString('received');

    expect(path, p.join(tempDir.path, 'file (3).txt'));
    expect(File(path).readAsStringSync(), 'received');
    expect(existingContent.readAsStringSync(), 'keep');
    expect(existingFile.readAsStringSync(), 'existing');
  });
}

/// The sanitizer lives in the Rust library, which is not loaded in unit tests.
class _MockRustLibApi implements RustLibApi {
  @override
  String crateApiFilenameSanitizeFileName({required String name}) => name;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('Not mocked: ${invocation.memberName}');
}
