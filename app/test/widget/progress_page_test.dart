import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/model/state/server/server_state.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/pages/progress_page.dart';
import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/http_provider.dart';
import 'package:localsend_app/provider/network/send_provider.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/util/notification_strings.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/rust/api/cancel.dart';
import 'package:localsend_isolates/rust/api/http.dart';
import 'package:localsend_isolates/rust/api/model.dart' show PrepareUploadRequestDto, PrepareUploadResponseDto, ProtocolType;
import 'package:localsend_isolates/rust/frb_generated.dart';
import 'package:localsend_isolates/util/transfer_notification.dart';
import 'package:refena_flutter/refena_flutter.dart';

import '../mocks.mocks.dart';

class _SyncState extends Fake implements SyncState {}

class _Settings extends Fake implements SettingsState {
  @override
  bool get createChecksums => false;

  @override
  bool get autoFinish => false;
}

class _TestSettingsService extends SettingsService {
  _TestSettingsService(super.persistence);

  @override
  SettingsState init() => _Settings();
}

class _NullServerService extends ServerService {
  @override
  ServerState? init() => null;
}

class _CancellationToken extends Fake implements RsCancellationToken {
  @override
  void cancel() {}
}

class _RustLibApi extends Fake implements RustLibApi {
  @override
  RsCancellationToken crateApiCancelCreateCancellationToken() => _CancellationToken();
}

class _HttpClient extends Fake implements RsHttpClient {
  final prepareUploadResponse = Completer<PrepareUploadResult>();
  final prepareUploadCalled = Completer<void>();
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
}

class _HttpClientCollection extends Fake implements HttpClientCollection {
  final RsHttpClient client;

  _HttpClientCollection(this.client);

  @override
  RsHttpClient pinnedTo(String fingerprint) => client;
}

void main() {
  setUpAll(() {
    TransferNotification.init(notificationStrings);
    RustLib.initMock(api: _RustLibApi());
  });

  testWidgets('ProgressPage exits queued/sending state and shows finishedError + retry icons on partial 500 batch failure', (tester) async {
    final client = _HttpClient();
    final uploadEvents = StreamController<HttpUploadEvent>();
    late Ref containerRef;

    await tester.pumpWidget(
      RefenaScope(
        overrides: [
          persistenceProvider.overrideWithValue(MockPersistenceService()),
          settingsProvider.overrideWithNotifier((_) => _TestSettingsService(MockPersistenceService())),
          serverProvider.overrideWithNotifier((_) => _NullServerService()),
          httpProvider.overrideWithBuilder((_) => _HttpClientCollection(client)),
          deviceFullInfoProvider.overrideWithBuilder((_) => _createDevice(fingerprint: 'self')),
          parentIsolateProvider.overrideWithReducer(
            notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
            reducer: {
              IsolateDiscoveryReportOutboundAction: null,
              IsolateHttpUploadFilesAction: (state) => (
                state,
                IsolateHttpUploadActionResult(taskId: 1, events: uploadEvents.stream),
              ),
            },
          ),
        ],
        child: MaterialApp(
          theme: ThemeData(inputDecorationTheme: const InputDecorationTheme(fillColor: Colors.grey)),
          home: Builder(
            builder: (context) {
              containerRef = context.ref;
              final sessions = context.watch(sendProvider);
              if (sessions.isEmpty) {
                return const Scaffold(body: SizedBox.shrink());
              }
              return ProgressPage(
                showAppBar: true,
                closeSessionOnClose: false,
                sessionId: sessions.keys.first,
              );
            },
          ),
        ),
      ),
    );

    final crossFiles = [
      for (final name in ['Folder/a.txt', 'Folder/b.txt', 'Folder/c.txt'])
        CrossFile(
          name: name,
          fileType: FileType.text,
          size: 5,
          thumbnail: null,
          asset: null,
          path: null,
          bytes: utf8.encode('hello'),
          lastModified: null,
          lastAccessed: null,
        ),
    ];

    final sessionFuture = containerRef
        .notifier(sendProvider)
        .startSession(
          target: _createDevice(fingerprint: 'target'),
          files: crossFiles,
          background: true,
        );

    await client.prepareUploadCalled.future;
    final fileIds = client.payload!.files.keys.toList();
    client.prepareUploadResponse.complete(
      PrepareUploadResult(
        statusCode: 200,
        response: PrepareUploadResponseDto(
          sessionId: 'remote-session',
          files: {
            for (var i = 0; i < fileIds.length; i++) fileIds[i]: 'token-$i',
          },
        ),
      ),
    );
    await tester.pump();

    uploadEvents.add(HttpUploadFileStartedEvent(fileId: fileIds[0]));
    uploadEvents.add(HttpUploadFileFinishedEvent(fileId: fileIds[0]));
    uploadEvents.add(HttpUploadFileStartedEvent(fileId: fileIds[1]));
    uploadEvents.add(HttpUploadFileFailedEvent(fileId: fileIds[1], error: '[500] Internal Server Error'));
    await tester.pump();
    await tester.pump();

    expect(find.text(t.general.queue), findsOneWidget);
    expect(find.byIcon(Icons.refresh), findsOneWidget);

    // Close stream prematurely while fileIds[2] is still queued.
    await uploadEvents.close();
    await sessionFuture;
    await tester.pumpAndSettle();

    expect(find.text(t.progressPage.total.title.finishedError), findsOneWidget);
    expect(find.text(t.general.queue), findsNothing);
    expect(find.byIcon(Icons.refresh), findsNWidgets(2));
  });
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
