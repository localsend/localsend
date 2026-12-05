import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/state/server/receive_session_state.dart';
import 'package:localsend_app/model/state/server/receiving_file.dart';
import 'package:localsend_app/model/state/server/server_state.dart';
import 'package:localsend_app/pages/receive_options_page.dart';
import 'package:localsend_app/pages/receive_page.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/selection/selected_receiving_files_provider.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/dto/file_dto.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';

import '../mocks.mocks.dart';

class _TestServerService extends ServerService {
  final ServerState _initialState;
  final List<String> updatedDirs = [];

  _TestServerService(this._initialState);

  @override
  ServerState? init() => _initialState;

  @override
  void setSessionDestinationDir(String destinationDirectory) {
    updatedDirs.add(destinationDirectory);
    state = state?.copyWith(
      session: state?.session?.copyWith(destinationDirectory: destinationDirectory),
    );
  }
}

class _TestSelectedFilesService extends SelectedReceivingFilesNotifier {
  final Map<String, String> _initial;

  _TestSelectedFilesService(this._initial);

  @override
  Map<String, String> init() => _initial;
}

const _sender = Device(
  signalingId: null,
  ip: '192.168.1.42',
  version: '2.0',
  port: 53317,
  alias: 'Sender',
  https: true,
  fingerprint: 'ABC123',
  deviceModel: null,
  deviceType: DeviceType.mobile,
  download: false,
  channels: [],
);

const _sampleFile = FileDto(
  id: '1',
  fileName: 'photo.jpg',
  size: 1024,
  fileType: FileType.image,
  hash: null,
  preview: null,
  metadata: null,
);

ServerState _buildServerState(String destinationDirectory) {
  return ServerState(
    alias: 'Receiver',
    port: 53317,
    https: true,
    session: ReceiveSessionState(
      sessionId: 'session-1',
      status: SessionStatus.waiting,
      sender: _sender,
      senderAlias: _sender.alias,
      files: {
        _sampleFile.id: const ReceivingFile(
          file: _sampleFile,
          token: null,
          desiredName: null,
          path: null,
          savedToGallery: false,
          errorMessage: null,
        ),
      },
      startTime: null,
      endTime: null,
      destinationDirectory: destinationDirectory,
      cacheDirectory: '/tmp',
      saveToGallery: false,
      createdDirectories: {},
    ),
    web: null,
  );
}

ReceivePageVm _buildVm() {
  return ReceivePageVm(
    status: SessionStatus.waiting,
    sender: _sender,
    showSenderInfo: true,
    files: const [_sampleFile],
    message: null,
    onAccept: () {},
    onDecline: () {},
    onClose: () {},
  );
}

void main() {
  testWidgets('stars, selects, and removes saved destination folders', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      final persistence = MockPersistenceService();
      when(persistence.getSavedDestinations()).thenReturn(['/home/user/Photos']);

      final serverService = _TestServerService(_buildServerState('/home/user/Downloads'));

      await tester.pumpWidget(
        RefenaScope(
          overrides: [
            persistenceProvider.overrideWithValue(persistence),
            serverProvider.overrideWithNotifier((ref) => serverService),
            selectedReceivingFilesProvider.overrideWithNotifier(
              (ref) => _TestSelectedFilesService({_sampleFile.id: _sampleFile.fileName}),
            ),
          ],
          child: MaterialApp(
            home: ReceiveOptionsPage(_buildVm()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Current folder is not starred yet.
      expect(find.text('/home/user/Downloads'), findsOneWidget);
      expect(find.byIcon(Icons.star_border), findsOneWidget);
      expect(find.byIcon(Icons.star), findsNothing);
      expect(find.text('Photos'), findsOneWidget);

      // Tap star to save current folder.
      await tester.tap(find.byIcon(Icons.star_border));
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.star), findsOneWidget);
      expect(find.byIcon(Icons.star_border), findsNothing);
      expect(find.text('Downloads'), findsOneWidget);
      verify(persistence.setSavedDestinations(['/home/user/Photos', '/home/user/Downloads'])).called(1);

      // Tap the 'Photos' chip to switch destination folder.
      await tester.tap(find.text('Photos'));
      await tester.pumpAndSettle();

      expect(serverService.updatedDirs, ['/home/user/Photos']);
      expect(find.text('/home/user/Photos'), findsOneWidget);
      expect(find.byIcon(Icons.star), findsOneWidget);

      // Tap filled star to unstar '/home/user/Photos'.
      await tester.tap(find.byIcon(Icons.star));
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.star_border), findsOneWidget);
      expect(find.text('Photos'), findsNothing);
      expect(find.text('Downloads'), findsOneWidget);
      verify(persistence.setSavedDestinations(['/home/user/Downloads'])).called(1);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('hides star button and saved folder chips on non-filesystem platforms', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      final persistence = MockPersistenceService();
      when(persistence.getSavedDestinations()).thenReturn(['/home/user/Downloads']);

      await tester.pumpWidget(
        RefenaScope(
          overrides: [
            persistenceProvider.overrideWithValue(persistence),
            serverProvider.overrideWithNotifier((ref) => _TestServerService(_buildServerState('/var/mobile/Documents'))),
            selectedReceivingFilesProvider.overrideWithNotifier(
              (ref) => _TestSelectedFilesService({_sampleFile.id: _sampleFile.fileName}),
            ),
          ],
          child: MaterialApp(
            home: ReceiveOptionsPage(_buildVm()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(t.receiveOptionsPage.appDirectory), findsOneWidget);
      expect(find.byIcon(Icons.star), findsNothing);
      expect(find.byIcon(Icons.star_border), findsNothing);
      expect(find.byType(InputChip), findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
