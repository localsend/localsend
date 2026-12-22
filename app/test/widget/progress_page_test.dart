import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/model/state/send/send_session_state.dart';
import 'package:localsend_app/model/state/server/receive_session_state.dart';
import 'package:localsend_app/model/state/server/receiving_file.dart';
import 'package:localsend_app/model/state/server/server_state.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/pages/progress_page.dart';
import 'package:localsend_app/provider/file_transfer_provider.dart';
import 'package:localsend_app/provider/network/send_provider.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/widget/custom_progress_bar.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/dto/file_dto.dart';
import 'package:localsend_isolates/model/file_status.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:refena_flutter/refena_flutter.dart';

import '../mocks.mocks.dart';

class _Settings extends Fake implements SettingsState {
  @override
  bool get autoFinish => false;
}

class _TestSettingsService extends SettingsService {
  _TestSettingsService(super.persistence);

  @override
  SettingsState init() => _Settings();
}

class _TestServerService extends ServerService {
  final ServerState _initialState;

  _TestServerService(this._initialState);

  @override
  ServerState? init() => _initialState;
}

class _TestSendNotifier extends SendNotifier {
  @override
  Map<String, SendSessionState> init() => const {};
}

const _sender = Device(
  signalingId: null,
  ip: '192.168.1.2',
  version: '2.2',
  port: 53317,
  https: true,
  fingerprint: 'sender',
  alias: 'Sender',
  deviceModel: 'Desktop',
  deviceType: DeviceType.desktop,
  download: false,
  channels: [],
);

ReceivingFile _makeZeroByteFile(String id, String name) {
  return ReceivingFile(
    file: FileDto(
      id: id,
      fileName: name,
      size: 0,
      fileType: FileType.text,
      hash: null,
      preview: null,
      metadata: null,
    ),
    token: 'token-$id',
    desiredName: name,
    path: '/tmp/$name',
    savedToGallery: false,
    errorMessage: null,
  );
}

void main() {
  testWidgets('overall progress bar is full when zero-byte transfer finishes', (tester) async {
    const sessionId = 'session-1';
    final files = {
      'f1': _makeZeroByteFile('f1', 'one.txt'),
      'f2': _makeZeroByteFile('f2', 'two.txt'),
      'f3': _makeZeroByteFile('f3', 'three.txt'),
    };

    final transferNotifier = FileTransferNotifier()
      ..setStatuses(
        sessionId: sessionId,
        statuses: {
          'f1': FileStatus.finished,
          'f2': FileStatus.finished,
          'f3': FileStatus.finished,
        },
      );

    final serverState = ServerState(
      alias: 'Receiver',
      port: 53317,
      https: true,
      web: null,
      session: ReceiveSessionState(
        sessionId: sessionId,
        status: SessionStatus.finished,
        sender: _sender,
        senderAlias: _sender.alias,
        files: files,
        startTime: 1000,
        endTime: 1100,
        destinationDirectory: '/tmp',
        cacheDirectory: '/tmp',
        saveToGallery: false,
        createdDirectories: {},
      ),
    );

    final persistence = MockPersistenceService();

    await tester.pumpWidget(
      RefenaScope(
        overrides: [
          persistenceProvider.overrideWithValue(persistence),
          settingsProvider.overrideWithNotifier((_) => _TestSettingsService(persistence)),
          serverProvider.overrideWithNotifier((_) => _TestServerService(serverState)),
          sendProvider.overrideWithNotifier((_) => _TestSendNotifier()),
          fileTransferProvider.overrideWithNotifier((_) => transferNotifier),
        ],
        child: MaterialApp(
          theme: ThemeData(
            inputDecorationTheme: const InputDecorationTheme(
              filled: true,
              fillColor: Colors.grey,
            ),
          ),
          home: const ProgressPage(
            showAppBar: false,
            closeSessionOnClose: true,
            sessionId: sessionId,
          ),
        ),
      ),
    );

    // Allow post-frame callback and TweenAnimationBuilder animation to complete.
    await tester.pumpAndSettle();

    final progressBar = tester.widget<CustomProgressBar>(find.byType(CustomProgressBar));
    expect(progressBar.progress, 1.0);
  });
}
