import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/model/persistence/color_mode.dart';
import 'package:localsend_app/model/send_mode.dart';
import 'package:localsend_app/model/state/server/receive_session_state.dart';
import 'package:localsend_app/model/state/server/receiving_file.dart';
import 'package:localsend_app/model/state/server/server_state.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/pages/receive_page.dart';
import 'package:localsend_app/pages/send_page.dart';
import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/file_transfer_provider.dart';
import 'package:localsend_app/provider/http_provider.dart';
import 'package:localsend_app/provider/network/send_provider.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/selection/selected_receiving_files_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_app/util/native/cache_helper.dart';
import 'package:localsend_app/util/notification_strings.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/dto/file_dto.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:localsend_isolates/rust/api/cancel.dart';
import 'package:localsend_isolates/rust/api/http.dart';
import 'package:localsend_isolates/rust/api/model.dart' show PrepareUploadRequestDto, PrepareUploadResponseDto, ProtocolType;
import 'package:localsend_isolates/rust/frb_generated.dart';
import 'package:localsend_isolates/util/transfer_notification.dart';
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/addons.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:routerino/routerino.dart';

import '../../mocks.mocks.dart';

class _SyncState extends Fake implements SyncState {}

class _Settings extends Fake implements SettingsState {
  @override
  bool get createChecksums => false;
  @override
  SendMode get sendMode => SendMode.single;
  @override
  ColorMode get colorMode => ColorMode.system;
  @override
  bool get autoFinish => false;
  @override
  bool get enableAnimations => false;
}

class _TestSettingsService extends SettingsService {
  _TestSettingsService(super.persistence);

  @override
  SettingsState init() => _Settings();
}

class _CancellationToken extends Fake implements RsCancellationToken {
  @override
  void cancel() {}
}

class _RustLibApi extends Fake implements RustLibApi {
  @override
  RsCancellationToken crateApiCancelCreateCancellationToken() => _CancellationToken();
}

/// A client whose prepare-upload request is answered by the test.
class _HttpClient extends Fake implements RsHttpClient {
  final prepareUploadResponse = Completer<PrepareUploadResult>();
  final prepareUploadCalled = Completer<void>();
  final canceledSessions = <String>[];
  PrepareUploadRequestDto? payload;

  @override
  Future<PrepareUploadResult> prepareUpload({
    required ProtocolType protocol,
    required String ip,
    required int port,
    required PrepareUploadRequestDto payload,
    String? publicKey,
    String? pin,
    required RsCancellationToken cancelToken,
  }) {
    this.payload = payload;
    prepareUploadCalled.complete();
    return prepareUploadResponse.future;
  }

  @override
  Future<void> cancel({required ProtocolType protocol, required String ip, required int port, required String sessionId}) async {
    canceledSessions.add(sessionId);
  }
}

class _HttpClientCollection extends Fake implements HttpClientCollection {
  final RsHttpClient client;

  _HttpClientCollection(this.client);

  @override
  RsHttpClient pinnedTo(String fingerprint) => client;
}

class _TestServer extends ServerService {
  void offer(Device sender, FileDto file) {
    state = ServerState(
      alias: 'A',
      port: 53317,
      https: true,
      web: null,
      session: ReceiveSessionState(
        sessionId: 'incoming',
        status: SessionStatus.waiting,
        sender: sender,
        senderAlias: sender.alias,
        files: {file.id: ReceivingFile(file: file, token: null, desiredName: null, path: null, savedToGallery: false, errorMessage: null)},
        startTime: null,
        endTime: null,
        destinationDirectory: '',
        cacheDirectory: '',
        saveToGallery: false,
        createdDirectories: {},
      ),
    );
  }
}

void main() {
  setUpAll(() {
    TransferNotification.init(notificationStrings);
    RustLib.initMock(api: _RustLibApi());
  });

  Future<void> finishSend(WidgetTester tester, {required bool incoming, bool skipped = false}) async {
    final client = _HttpClient();
    final persistence = MockPersistenceService();
    when(persistence.getFavorites()).thenReturn([]);
    final ref = RefenaContainer(
      overrides: [
        persistenceProvider.overrideWithValue(persistence),
        settingsProvider.overrideWithNotifier((_) => _TestSettingsService(persistence)),
        httpProvider.overrideWithBuilder((_) => _HttpClientCollection(client)),
        deviceFullInfoProvider.overrideWithBuilder((_) => _createDevice(fingerprint: 'self')),
        tvProvider.overrideWithValue(false),
        globalReduxProvider.overrideWithGlobalReducer(reducer: {ClearCacheAction: null}),
        serverProvider.overrideWithNotifier((_) => _TestServer()),
        parentIsolateProvider.overrideWithReducer(
          notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
          reducer: {
            IsolateDiscoveryReportOutboundAction: null,
            IsolateHttpUploadFilesAction: (state) => (
              state,
              IsolateHttpUploadActionResult(
                taskId: 1,
                events: Stream<HttpUploadEvent>.value(HttpUploadFileFinishedEvent(fileId: client.payload!.files.keys.single)),
              ),
            ),
          },
        ),
      ],
    );
    final oldKey = Routerino.navigatorKey;
    addTearDown(() => Routerino.navigatorKey = oldKey);
    Routerino.navigatorKey = ref.read(navigationProvider).key;
    await tester.pumpWidget(
      RefenaScope.withContainer(
        container: ref,
        child: MaterialApp(
          navigatorKey: Routerino.navigatorKey,
          theme: getTheme(ColorMode.system, Colors.blue, Brightness.light, null, isTv: false),
          home: const Scaffold(),
        ),
      ),
    );

    final bytes = utf8.encode('A sends a blue note.\n');
    final send = ref
        .notifier(sendProvider)
        .startSession(
          target: _createDevice(fingerprint: 'B'),
          files: [
            CrossFile(
              name: 'blue.txt',
              fileType: FileType.other,
              size: bytes.length,
              thumbnail: null,
              asset: null,
              path: null,
              bytes: bytes,
              lastModified: null,
              lastAccessed: null,
            ),
          ],
          background: false,
        );
    await tester.pumpAndSettle();
    var accepted = false;
    if (incoming) {
      final sender = _createDevice(fingerprint: 'C');
      const file = FileDto(id: 'green', fileName: 'green.txt', size: 33, fileType: FileType.other, hash: null, preview: null, metadata: null);
      final server = ref.notifier(serverProvider) as _TestServer;
      server.offer(sender, file);
      ref.notifier(selectedReceivingFilesProvider).setFiles([file]);
      unawaited(
        Routerino.context.push(
          () => ReceivePage(
            ViewProvider(
              (_) => ReceivePageVm(
                status: SessionStatus.waiting,
                sender: sender,
                showSenderInfo: true,
                files: const [file],
                message: null,
                onAccept: () => accepted = true,
                onDecline: () {},
                onClose: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(t.general.accept), findsOneWidget);
    }
    client.prepareUploadResponse.complete(
      skipped
          ? const PrepareUploadResult(statusCode: 204, response: null)
          : PrepareUploadResult(
              statusCode: 200,
              response: PrepareUploadResponseDto(sessionId: 'remote', files: {client.payload!.files.keys.single: 'token'}),
            ),
    );
    await tester.pumpAndSettle();
    await send;
    if (!skipped) {
      expect(find.text(t.progressPage.titleSending), findsOneWidget);
      expect(find.text('blue.txt'), findsOneWidget);
      expect(find.text('green.txt'), findsNothing);
      await tester.tap(find.widgetWithText(TextButton, t.general.done));
      await tester.pumpAndSettle();
    }
    expect(find.byType(SendPage, skipOffstage: false), findsNothing);
    expect(ref.read(sendProvider), isEmpty);
    if (!incoming) {
      expect(Routerino.navigatorKey.currentState!.canPop(), isFalse);
      return;
    }
    expect(ref.read(serverProvider)?.session?.sessionId, 'incoming');
    await tester.tap(find.text(t.general.accept));
    await tester.pump();
    expect(accepted, isTrue);
  }

  testWidgets('finishing a send leaves an unrelated incoming offer actionable', (tester) => finishSend(tester, incoming: true));
  testWidgets('an empty selection leaves an unrelated incoming offer actionable', (tester) => finishSend(tester, incoming: true, skipped: true));
  testWidgets('finishing a send without an incoming offer returns home', (tester) => finishSend(tester, incoming: false));

  test('Should cancel the remote session when the prepare-upload response arrives after a local cancel', () async {
    final client = _HttpClient();
    final ref = RefenaContainer(
      overrides: [
        persistenceProvider.overrideWithValue(MockPersistenceService()),
        settingsProvider.overrideWithNotifier((ref) => _TestSettingsService(MockPersistenceService())),
        httpProvider.overrideWithBuilder((_) => _HttpClientCollection(client)),
        deviceFullInfoProvider.overrideWithBuilder((_) => _createDevice(fingerprint: 'self')),
        parentIsolateProvider.overrideWithReducer(
          notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
          reducer: {
            IsolateDiscoveryReportOutboundAction: null,
          },
        ),
      ],
    );

    final session = ref
        .notifier(sendProvider)
        .startSession(
          target: _createDevice(fingerprint: 'target'),
          files: [
            const CrossFile(
              name: 'a.txt',
              fileType: FileType.text,
              size: 1,
              thumbnail: null,
              asset: null,
              path: null,
              bytes: [97],
              lastModified: null,
              lastAccessed: null,
            ),
          ],
          background: true,
        );

    await client.prepareUploadCalled.future;
    final sessionId = ref.read(sendProvider).keys.single;

    ref.notifier(sendProvider).cancelSession(sessionId);
    // The receiver had already answered.
    client.prepareUploadResponse.complete(
      const PrepareUploadResult(
        statusCode: 200,
        response: PrepareUploadResponseDto(sessionId: 'remote-session', files: {'file-id': 'token'}),
      ),
    );
    await session;

    expect(ref.read(sendProvider), isEmpty);
    expect(ref.read(fileTransferProvider).getData(), isEmpty);
    expect(client.canceledSessions, ['remote-session']);
  });

  for (final text in ['Hello, 你好 👋', 'a' * 16384, 'a' * 105000, '中' * 6000]) {
    final bytes = utf8.encode(text);
    test('inline preview is bounded without losing ${bytes.length} bytes of text', () async {
      final client = _HttpClient();
      final ref = RefenaContainer(
        overrides: [
          settingsProvider.overrideWithNotifier((ref) => _TestSettingsService(MockPersistenceService())),
          httpProvider.overrideWithBuilder((_) => _HttpClientCollection(client)),
          deviceFullInfoProvider.overrideWithBuilder((_) => _createDevice(fingerprint: 'self')),
          parentIsolateProvider.overrideWithReducer(
            notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
            reducer: {IsolateDiscoveryReportOutboundAction: null},
          ),
        ],
      );
      addTearDown(ref.disposeContainer);
      final session = ref
          .notifier(sendProvider)
          .startSession(
            target: _createDevice(fingerprint: 'target'),
            files: [
              CrossFile(
                name: 'message.txt',
                fileType: FileType.text,
                size: bytes.length,
                thumbnail: null,
                asset: null,
                path: null,
                bytes: bytes,
                lastModified: null,
                lastAccessed: null,
              ),
            ],
            background: true,
          );
      await client.prepareUploadCalled.future;
      final sessionId = ref.read(sendProvider).keys.single;
      final sendingFile = ref.read(sendProvider)[sessionId]!.files.values.single;
      expect(client.payload!.files.values.single.preview, bytes.length <= 16384 ? text : isNull);
      expect(sendingFile.bytes, bytes);
      expect(sendingFile.file.size, bytes.length);

      ref.notifier(sendProvider).cancelSession(sessionId);
      client.prepareUploadResponse.complete(
        const PrepareUploadResult(
          statusCode: 200,
          response: PrepareUploadResponseDto(sessionId: 'remote', files: {}),
        ),
      );
      await session;
    });
  }
}

Device _createDevice({required String fingerprint}) {
  return Device(
    signalingId: null,
    ip: '192.168.1.2',
    version: '2.1',
    port: 53317,
    https: true,
    fingerprint: fingerprint,
    alias: 'Nice Banana',
    deviceModel: 'Pixel',
    deviceType: DeviceType.mobile,
    download: false,
    channels: [HttpChannel(host: '192.168.1.2', port: 53317, https: true)],
  );
}
