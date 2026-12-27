import 'package:collection/collection.dart';
import 'package:localsend_isolates/model/dto/file_dto.dart';
import 'package:localsend_isolates/util/file_path_helper.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:uuid/uuid.dart';

const _uuid = Uuid();

/// Manages files to be selected to receive.
/// Never disposed; it is re-seeded via [SelectedReceivingFilesNotifier.setFiles] before each [ReceivePage] is pushed.
/// Map: FileId -> FileName
final selectedReceivingFilesProvider = NotifierProvider<SelectedReceivingFilesNotifier, Map<String, String>>((ref) {
  return SelectedReceivingFilesNotifier();
});

class SelectedReceivingFilesNotifier extends Notifier<Map<String, String>> {
  SelectedReceivingFilesNotifier();

  // Skipped files must stay out of state because it is also the accept payload.
  final _skippedNames = <String, String>{};

  @override
  Map<String, String> init() {
    return {};
  }

  void setFiles(List<FileDto> files) {
    _skippedNames.clear();
    state = {
      for (final f in files) f.id: f.fileName, // by default, accept all files and take their original name
    };
  }

  void unselect(String fileId) {
    final fileName = state[fileId];
    if (fileName == null) {
      return;
    }
    _skippedNames[fileId] = fileName;
    state = {...state}..remove(fileId);
  }

  void select(FileDto file) {
    state = {
      ...state,
      file.id: state[file.id] ?? _skippedNames.remove(file.id) ?? file.fileName,
    };
  }

  void rename(String fileId, String fileName) {
    state = {...state}..update(fileId, (_) => fileName);
  }

  void applyRandom() {
    state = {
      for (final entry in state.entries) entry.key: entry.value.withFileNameKeepExtension(_uuid.v4()),
    };
  }

  void applyCounter({
    required String prefix,
    required bool padZero,
    required bool sortFirst,
  }) {
    final files = state.entries.toList();
    if (sortFirst) {
      files.sort((a, b) => a.value.compareTo(b.value));
    }
    final maxKeyStringLength = files.length.toString().length;
    state = Map.fromEntries(
      files.mapIndexed((index, element) {
        String number = (index + 1).toString();
        if (padZero) {
          number = number.padLeft(maxKeyStringLength, '0');
        }
        return MapEntry(element.key, element.value.withFileNameKeepExtension('$prefix$number'));
      }),
    );
  }
}
