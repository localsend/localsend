import 'package:localsend_app/provider/selection/selected_receiving_files_provider.dart';
import 'package:localsend_isolates/model/dto/file_dto.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:test/test.dart';

const _first = FileDto(
  id: 'first',
  fileName: 'inbox.TXT',
  size: 13,
  fileType: FileType.text,
  hash: null,
  preview: null,
  metadata: null,
);

const _second = FileDto(
  id: 'second',
  fileName: 'notes.txt',
  size: 6,
  fileType: FileType.text,
  hash: null,
  preview: null,
  metadata: null,
);

void main() {
  test('reselecting a skipped file restores its confirmed name', () {
    final service = Notifier.test(notifier: SelectedReceivingFilesNotifier(), initialState: <String, String>{});
    final notifier = service.notifier;
    notifier.setFiles([_first, _second]);
    notifier.rename(_first.id, 'final-copy.csv');
    notifier.rename(_second.id, 'notes-copy.txt');

    notifier.unselect(_first.id);
    expect(service.state, {_second.id: 'notes-copy.txt'});

    notifier.select(_first);
    expect(service.state, {_first.id: 'final-copy.csv', _second.id: 'notes-copy.txt'});

    notifier.unselect(_first.id);
    notifier.select(_first);
    expect(service.state[_first.id], 'final-copy.csv');
  });

  test('reset discards remembered names and accepts all files again', () {
    final service = Notifier.test(notifier: SelectedReceivingFilesNotifier(), initialState: <String, String>{});
    final notifier = service.notifier;
    notifier.setFiles([_first, _second]);
    notifier.rename(_first.id, 'final-copy.csv');
    notifier.unselect(_first.id);

    notifier.setFiles([_first, _second]);
    expect(service.state, {_first.id: _first.fileName, _second.id: _second.fileName});

    notifier.unselect(_first.id);
    notifier.select(_first);
    expect(service.state, {_first.id: _first.fileName, _second.id: _second.fileName});
  });

  test('pads counters to the width of the file count', () {
    final service = Notifier.test(
      notifier: SelectedReceivingFilesNotifier(),
      initialState: {for (var i = 0; i < 12; i++) '$i': 'original-$i.txt'},
    );

    service.notifier.applyCounter(prefix: 'file-', padZero: true, sortFirst: false);

    expect(service.state.values, [
      'file-01.txt',
      'file-02.txt',
      'file-03.txt',
      'file-04.txt',
      'file-05.txt',
      'file-06.txt',
      'file-07.txt',
      'file-08.txt',
      'file-09.txt',
      'file-10.txt',
      'file-11.txt',
      'file-12.txt',
    ]);
  });
}
