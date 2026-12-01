import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/persistence/color_mode.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/pages/receive_page.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/selection/selected_receiving_files_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_app/widget/watcher/shortcut_watcher.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/dto/file_dto.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';

import '../mocks.mocks.dart';

class _TestSettings extends Fake implements SettingsState {
  @override
  ColorMode get colorMode => ColorMode.localsend;
}

class _TestSettingsService extends SettingsService {
  _TestSettingsService(super.persistence);

  @override
  SettingsState init() => _TestSettings();
}

class _SelectedFiles extends SelectedReceivingFilesNotifier {
  @override
  Map<String, String> init() => {'1': 'test.txt'};
}

void main() {
  Future<void> pumpReceivePage(
    WidgetTester tester, {
    required bool isTv,
    required VoidCallback onAccept,
  }) async {
    final persistence = MockPersistenceService();
    when(persistence.getFavorites()).thenReturn([]);
    const files = [
      FileDto(
        id: '1',
        fileName: 'test.txt',
        size: 1,
        fileType: FileType.text,
        hash: null,
        preview: null,
        metadata: null,
      ),
    ];
    final vm = ViewProvider(
      (ref) => ReceivePageVm(
        status: SessionStatus.waiting,
        sender: Device.empty.copyWith(alias: 'Sender', https: true),
        showSenderInfo: true,
        files: files,
        message: null,
        onAccept: onAccept,
        onDecline: () => fail('The transfer should not be declined'),
        onClose: () {},
      ),
    );

    await tester.pumpWidget(
      RefenaScope(
        overrides: [
          persistenceProvider.overrideWithValue(persistence),
          settingsProvider.overrideWithNotifier(
            (_) => _TestSettingsService(persistence),
          ),
          selectedReceivingFilesProvider.overrideWithNotifier(
            (_) => _SelectedFiles(),
          ),
          tvProvider.overrideWithValue(isTv),
        ],
        child: ShortcutWatcher(child: MaterialApp(home: ReceivePage(vm))),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'TV directional focus moves between Decline and Accept, and Select accepts',
    (tester) async {
      var accepted = 0;
      await pumpReceivePage(tester, isTv: true, onAccept: () => accepted++);

      BorderSide outline(String label) {
        final button = find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate(
            (widget) => widget is ElevatedButton,
          ),
        );
        final material = tester.widget<Material>(
          find.descendant(of: button, matching: find.byType(Material)),
        );
        return (material.shape! as OutlinedBorder).side;
      }

      expect(outline(t.general.decline).width, greaterThan(0));
      expect(outline(t.general.accept), BorderSide.none);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(outline(t.general.decline), BorderSide.none);
      expect(outline(t.general.accept).width, greaterThan(0));

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(outline(t.general.decline).width, greaterThan(0));

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(accepted, 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      expect(accepted, 1);
    },
  );

  testWidgets('Enter accepts on non-TV devices when the receive page opens', (
    tester,
  ) async {
    var accepted = 0;
    await pumpReceivePage(tester, isTv: false, onAccept: () => accepted++);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(accepted, 1);
  });
}
