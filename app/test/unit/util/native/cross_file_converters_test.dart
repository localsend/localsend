import 'dart:io';

import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/util/native/cross_file_converters.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/rust/api/model.dart';
import 'package:localsend_isolates/rust/frb_generated.dart';
import 'package:mockito/mockito.dart';
import 'package:test/test.dart';

const _refreshedModified = '2026-01-02T03:04:05.123456789Z';
const _refreshedAccessed = '2026-01-03T03:04:05.123456789Z';

class _RustLibApi extends Fake implements RustLibApi {
  @override
  Future<FileMetadata?> crateApiMetadataReadFileMetadata({required String path}) async {
    return const FileMetadata(
      modified: _refreshedModified,
      accessed: _refreshedAccessed,
    );
  }
}

CrossFile _crossFile({
  required String name,
  required int size,
  String? path,
  List<int>? bytes,
  String? lastModified,
  String? lastAccessed,
}) {
  return CrossFile(
    name: name,
    fileType: FileType.other,
    size: size,
    thumbnail: null,
    asset: null,
    path: path,
    bytes: bytes,
    lastModified: lastModified,
    lastAccessed: lastAccessed,
  );
}

void main() {
  setUpAll(() {
    RustLib.initMock(api: _RustLibApi());
  });

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('cross_file_refresh_test_');
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  test('refreshes size and timestamps of a file edited after selection', () async {
    final file = File('${tempDir.path}/note.txt');
    await file.writeAsString('seed\n');

    // The snapshot taken when the file was selected.
    final selected = _crossFile(
      name: 'note.txt',
      size: 5,
      path: file.path,
      lastModified: '2023-01-01T00:00:00.000000000Z',
      lastAccessed: '2023-01-01T00:00:00.000000000Z',
    );

    // The file is edited before anything is sent.
    await file.writeAsString('Friday changed to Saturday.\n');

    final refreshed = await selected.refreshedMetadata();

    expect(refreshed.size, await file.length());
    expect(refreshed.size, isNot(selected.size));
    expect(refreshed.lastModified, _refreshedModified);
    expect(refreshed.lastAccessed, _refreshedAccessed);
    expect(refreshed.path, selected.path);
    expect(refreshed.name, selected.name);
  });

  test('leaves in-memory files unchanged', () async {
    final selected = _crossFile(
      name: 'message.txt',
      size: 3,
      bytes: [97, 98, 99],
      lastModified: '2023-01-01T00:00:00.000000000Z',
    );

    final refreshed = await selected.refreshedMetadata();

    expect(identical(refreshed, selected), isTrue);
  });

  test('leaves files that no longer exist unchanged', () async {
    final selected = _crossFile(
      name: 'gone.txt',
      size: 42,
      path: '${tempDir.path}/gone.txt',
      lastModified: '2023-01-01T00:00:00.000000000Z',
      lastAccessed: '2023-01-02T00:00:00.000000000Z',
    );

    final refreshed = await selected.refreshedMetadata();

    expect(identical(refreshed, selected), isTrue);
  });
}
