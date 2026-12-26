import 'dart:io';

import 'package:localsend_app/provider/selection/selected_sending_files_provider.dart';
import 'package:localsend_app/util/native/cross_file_converters.dart';
import 'package:localsend_isolates/rust/api/model.dart' show FileMetadata;
import 'package:localsend_isolates/rust/frb_generated.dart';
import 'package:mockito/mockito.dart';
import 'package:path/path.dart' as p;
import 'package:refena_flutter/refena_flutter.dart';
import 'package:test/test.dart';

class _RustLibApi extends Fake implements RustLibApi {
  @override
  Future<FileMetadata?> crateApiMetadataReadFileMetadata({required String path}) async => null;
}

void main() {
  setUpAll(() => RustLib.initMock(api: _RustLibApi()));

  test('adding a parent directory prefixes every file already selected through a subdirectory', () async {
    final root = await Directory.systemTemp.createTemp('selection');
    addTearDown(() => root.delete(recursive: true));
    final parent = p.join(root.path, 'packet');
    final child = p.join(parent, 'notes');
    await File(p.join(child, 'section', 'report.txt')).create(recursive: true);
    await File(p.join(child, 'report.txt')).create();
    await File(p.join(parent, 'report.txt')).create();

    final service = ReduxNotifier.test(redux: SelectedSendingFilesNotifier());
    await service.dispatchAsync(AddDirectoryAction(child));
    final original = service.state;
    expect(original.map((file) => file.name), unorderedEquals(['notes/report.txt', 'notes/section/report.txt']));

    await service.dispatchAsync(AddDirectoryAction(parent));
    expect(service.state.map((file) => file.name), [...original.map((file) => 'packet/${file.name}'), 'packet/report.txt']);
    expect(service.state.take(original.length).map((file) => file.path), original.map((file) => file.path));
  });

  for (final directoryFirst in [false, true]) {
    test('preserves nested paths when selecting the ${directoryFirst ? 'directory' : 'file'} first', () async {
      final root = await Directory.systemTemp.createTemp('selection');
      addTearDown(() => root.delete(recursive: true));
      final folder = p.join(root.path, 'packet');
      final nested = p.join(folder, 'notes', 'report.txt');
      await File(nested).create(recursive: true);
      await File(p.join(folder, 'report.txt')).create();

      final service = ReduxNotifier.test(redux: SelectedSendingFilesNotifier());
      final addFile = AddFilesAction<File>(files: [File(nested)], converter: CrossFileConverters.convertFile);

      if (directoryFirst) {
        await service.dispatchAsync(AddDirectoryAction(folder));
        await service.dispatchAsync(addFile);
      } else {
        await service.dispatchAsync(addFile);
        await service.dispatchAsync(AddDirectoryAction(folder));
      }

      void checkSelection() {
        expect(service.state.map((file) => file.name), unorderedEquals(['packet/notes/report.txt', 'packet/report.txt']));
        expect(service.state.singleWhere((file) => file.path == nested).name, 'packet/notes/report.txt');
      }

      checkSelection();
      await service.dispatchAsync(AddDirectoryAction(folder));
      await service.dispatchAsync(AddDirectoryAction(p.dirname(nested)));
      checkSelection();
    });
  }
}
