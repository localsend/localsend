import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/state/server/receive_session_state.dart';
import 'package:localsend_app/model/state/server/server_state.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/pages/progress_page.dart';
import 'package:localsend_app/pages/send_page.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:refena_flutter/addons.dart';
import 'package:refena_flutter/refena_flutter.dart';

import '../mocks.mocks.dart';

class _Settings extends Fake implements SettingsState {
  @override
  bool get autoFinish => false;
}

class _SettingsService extends SettingsService {
  _SettingsService() : super(MockPersistenceService());

  @override
  SettingsState init() => _Settings();
}

class _Sender extends Fake implements Device {}

class _Server extends ServerService {
  bool closed = false;

  @override
  ServerState init() => ServerState(
    alias: 'Receiver',
    port: 53317,
    https: false,
    web: null,
    session: ReceiveSessionState(
      sessionId: 'incoming',
      status: SessionStatus.finished,
      sender: _Sender(),
      senderAlias: 'Sender',
      files: {},
      startTime: null,
      endTime: null,
      destinationDirectory: '/tmp',
      cacheDirectory: '/tmp',
      saveToGallery: false,
      createdDirectories: {},
    ),
  );

  @override
  void closeSession() {
    closed = true;
    state = state!.copyWith(session: null);
  }
}

void main() {
  for (final pendingSend in [false, true]) {
    testWidgets('Done after receiving returns to ${pendingSend ? "the pending send" : "home"}', (tester) async {
      final server = _Server();
      await tester.pumpWidget(
        RefenaScope(
          overrides: [
            serverProvider.overrideWithNotifier((_) => server),
            settingsProvider.overrideWithNotifier((_) => _SettingsService()),
          ],
          child: Builder(
            builder: (context) => MaterialApp(
              navigatorKey: context.read(navigationProvider).key,
              onGenerateRoute: (_) => null,
              initialRoute: '/progress',
              onGenerateInitialRoutes: (_) => [
                MaterialPageRoute<void>(builder: (_) => const Text('Home')),
                if (pendingSend)
                  MaterialPageRoute<void>(
                    settings: RouteSettings(name: '$SendPage'),
                    builder: (_) => const Text('Waiting for recipient'),
                  ),
                MaterialPageRoute<void>(builder: (_) => const Text('Receive')),
                MaterialPageRoute<void>(builder: (_) => const ProgressPage(showAppBar: false, closeSessionOnClose: true, sessionId: 'incoming')),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.general.done).last);
      await tester.pumpAndSettle();
      expect(server.closed, isTrue);
      expect(find.text(pendingSend ? 'Waiting for recipient' : 'Home'), findsOneWidget);
    });
  }
}
