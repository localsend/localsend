import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/provider/selection/selected_sending_files_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';

void main() {
  for (final flag in ['--text', '-t']) {
    test('$flag preserves indentation and trailing newlines', () async {
      final ref = RefenaContainer();
      addTearDown(() => ref.dispose(selectedSendingFilesProvider));
      const message = '\t  status: ready\n\n';
      final added = await ref.redux(selectedSendingFilesProvider).dispatchAsyncTakeResult(LoadSelectionFromArgsAction([flag, message]));
      expect(added, isTrue);
      final file = ref.read(selectedSendingFilesProvider).single;
      expect(file.bytes, utf8.encode(message));
      expect(file.size, utf8.encode(message).length);
    });
  }

  test('ignores whitespace-only text arguments', () async {
    final ref = RefenaContainer();
    addTearDown(() => ref.dispose(selectedSendingFilesProvider));
    final added = await ref.redux(selectedSendingFilesProvider).dispatchAsyncTakeResult(LoadSelectionFromArgsAction(['--text', ' \t\n']));
    expect(added, isFalse);
    expect(ref.read(selectedSendingFilesProvider), isEmpty);
  });
}
