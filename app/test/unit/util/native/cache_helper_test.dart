import 'dart:async';
import 'dart:io';

import 'package:localsend_app/util/native/cache_helper.dart';
import 'package:test/test.dart';

void main() {
  test('cache cleanup completes only after temporary file deletion', () async {
    final file = _ControlledFile();
    var completed = false;
    final cleanup = clearTemporaryCacheFiles(_ControlledDirectory(Stream.value(file))).then((_) => completed = true);

    try {
      await file.deleteStarted.future;
      await Future<void>.delayed(Duration.zero);
      expect(completed, isFalse);
    } finally {
      file.deleteFinished.complete(file);
      await cleanup;
    }
    expect(completed, isTrue);
  });

  test('cache cleanup removes files and the copies of shared documents, but no other folder', () async {
    final cache = Directory.systemTemp.createTempSync('cache_helper_test');
    addTearDown(() => cache.deleteSync(recursive: true));
    File('${cache.path}/photo.jpg').writeAsStringSync('a');
    File('${cache.path}/shared_documents/1/report.pdf')
      ..createSync(recursive: true)
      ..writeAsStringSync('b');
    File('${cache.path}/other/kept.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync('c');

    await clearTemporaryCacheFiles(cache);

    expect(cache.listSync(recursive: true).map((entry) => entry.path), unorderedEquals(['${cache.path}/other', '${cache.path}/other/kept.txt']));
  });
}

class _ControlledDirectory implements Directory {
  final Stream<FileSystemEntity> entries;

  _ControlledDirectory(this.entries);

  @override
  Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) => entries;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ControlledFile implements File {
  final deleteStarted = Completer<void>();
  final deleteFinished = Completer<File>();

  @override
  Future<File> delete({bool recursive = false}) {
    deleteStarted.complete();
    return deleteFinished.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
