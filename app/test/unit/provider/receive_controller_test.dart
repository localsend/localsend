import 'package:localsend_app/model/state/server/receive_session_state.dart';
import 'package:localsend_app/model/state/server/receiving_file.dart';
import 'package:localsend_app/model/state/server/server_state.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/provider/file_transfer_provider.dart';
import 'package:localsend_app/provider/network/server/controller/receive_controller.dart';
import 'package:localsend_app/provider/network/server/server_utils.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/dto/file_dto.dart';
import 'package:localsend_isolates/model/file_status.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:test/test.dart';

import '../../mocks.mocks.dart';

class _Settings extends Fake implements SettingsState {
  @override
  bool get quickSave => false;

  @override
  bool get quickSaveFromFavorites => false;
}

class _TestSettingsService extends SettingsService {
  _TestSettingsService(super.persistence);

  @override
  SettingsState init() => _Settings();
}

final _refProvider = Provider((ref) => ref);

const _sessionId = 'session';
const _fileId = 'file';

void main() {
  late RefenaContainer ref;
  late ServerState? state;
  late ReceiveController controller;

  setUp(() {
    final persistence = MockPersistenceService();
    ref = RefenaContainer(
      overrides: [
        persistenceProvider.overrideWithValue(persistence),
        settingsProvider.overrideWithNotifier((_) => _TestSettingsService(persistence)),
      ],
    );
    state = _serverState(fileSize: 200);
    controller = ReceiveController(
      ServerUtils(
        refFunc: () => ref.read(_refProvider),
        getState: () => state!,
        getStateOrNull: () => state,
        setState: (builder) => state = builder(state),
      ),
    );
    ref.notifier(fileTransferProvider).setStatus(sessionId: _sessionId, fileId: _fileId, status: FileStatus.sending);
  });

  double progress() => ref.read(fileTransferProvider).getProgress(sessionId: _sessionId, fileId: _fileId);
  FileStatus status() => ref.read(fileTransferProvider).getStatus(sessionId: _sessionId, fileId: _fileId);

  test('Should keep the measured progress of a file that failed', () async {
    controller.onFileUploadProgress(HttpServerFileUploadProgressEvent(sessionId: _sessionId, fileId: _fileId, progress: 16 / 200));
    await controller.onFileUploadResult(_result(error: 'Expected 200 bytes, received 16'));

    expect(status(), FileStatus.failed);
    expect(state!.session!.status, SessionStatus.finishedWithErrors);
    expect(progress(), 16 / 200);
  });

  test('Should not report progress for a file that failed before any byte arrived', () async {
    await controller.onFileUploadResult(_result(error: 'Upload aborted'));

    expect(status(), FileStatus.failed);
    expect(progress(), 0);
  });

  test('Should set the progress to 100% when the retry of a failed file succeeds', () async {
    controller.onFileUploadProgress(HttpServerFileUploadProgressEvent(sessionId: _sessionId, fileId: _fileId, progress: 16 / 200));
    await controller.onFileUploadResult(_result(error: 'Expected 200 bytes, received 16'));
    await controller.onFileUploadResult(_result(error: null));

    expect(status(), FileStatus.finished);
    expect(state!.session!.status, SessionStatus.finished);
    expect(progress(), 1);
  });
}

HttpServerFileUploadResultEvent _result({required String? error}) => HttpServerFileUploadResultEvent(
  sessionId: _sessionId,
  fileId: _fileId,
  path: error == null ? '/downloads/sample.dat' : null,
  savedToGallery: false,
  error: error,
);

ServerState _serverState({required int fileSize}) => ServerState(
  alias: 'Receiver',
  port: 53317,
  https: true,
  web: null,
  session: ReceiveSessionState(
    sessionId: _sessionId,
    status: SessionStatus.sending,
    sender: Device.empty,
    senderAlias: 'Sender',
    files: {
      _fileId: ReceivingFile(
        file: FileDto(
          id: _fileId,
          fileName: 'sample.dat',
          size: fileSize,
          fileType: FileType.other,
          hash: null,
          preview: null,
          metadata: null,
        ),
        token: 'token',
        desiredName: 'sample.dat',
        path: null,
        savedToGallery: false,
        errorMessage: null,
      ),
    },
    startTime: null,
    endTime: null,
    destinationDirectory: '/downloads',
    cacheDirectory: '/cache',
    saveToGallery: false,
    createdDirectories: {},
  ),
);
