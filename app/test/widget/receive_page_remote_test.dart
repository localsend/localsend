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
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/dto/file_dto.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';

import '../mocks.mocks.dart';

class _Settings extends Fake implements SettingsState {
  @override
  ColorMode get colorMode => ColorMode.system;
}

class _TestSettingsService extends SettingsService {
  _TestSettingsService(super.persistence);

  @override
  SettingsState init() => _Settings();
}

class _TestSelection extends SelectedReceivingFilesNotifier {
  @override
  Map<String, String> init() => {'file': 'photo.png'};
}

void main() {
  Future<void> verifyAcceptance(WidgetTester tester, TextDirection direction, List<LogicalKeyboardKey> keys) async {
    final persistence = MockPersistenceService();
    when(persistence.getFavorites()).thenReturn([]);
    var accepted = false;
    final view = ViewProvider(
      (_) => ReceivePageVm(
        status: SessionStatus.waiting,
        sender: const Device(
          signalingId: null,
          ip: '192.0.2.10',
          version: '2.0',
          port: 53317,
          alias: 'Phone',
          https: true,
          fingerprint: 'TEST',
          deviceModel: null,
          deviceType: DeviceType.mobile,
          download: false,
          channels: [],
        ),
        showSenderInfo: true,
        files: const [
          FileDto(id: 'file', fileName: 'photo.png', size: 123, fileType: FileType.image, hash: null, preview: null, metadata: null),
        ],
        message: null,
        onAccept: () => accepted = true,
        onDecline: () {},
        onClose: () {},
      ),
    );

    await tester.pumpWidget(
      RefenaScope(
        overrides: [
          persistenceProvider.overrideWithValue(persistence),
          settingsProvider.overrideWithNotifier((_) => _TestSettingsService(persistence)),
          selectedReceivingFilesProvider.overrideWithNotifier((_) => _TestSelection()),
        ],
        child: MaterialApp(
          home: Directionality(textDirection: direction, child: ReceivePage(view)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final rejectButton = find.widgetWithText(ElevatedButton, t.general.decline);
    final acceptButton = find.widgetWithText(ElevatedButton, t.general.accept);
    expect(rejectButton, findsOneWidget);
    expect(tester.widget<ElevatedButton>(acceptButton).onPressed, isNotNull);

    for (final key in keys) {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    expect(accepted, isTrue);
  }

  testWidgets('an incoming file can be accepted with directional keys', (tester) async {
    await verifyAcceptance(tester, TextDirection.ltr, [LogicalKeyboardKey.arrowLeft, LogicalKeyboardKey.arrowRight, LogicalKeyboardKey.select]);
  });

  testWidgets('directional focus follows the action positions in right-to-left layouts', (tester) async {
    await verifyAcceptance(tester, TextDirection.rtl, [LogicalKeyboardKey.arrowRight, LogicalKeyboardKey.arrowLeft, LogicalKeyboardKey.select]);
  });

  testWidgets('Enter still accepts an incoming file before a button has focus', (tester) async {
    await verifyAcceptance(tester, TextDirection.ltr, [LogicalKeyboardKey.enter]);
  });
}
