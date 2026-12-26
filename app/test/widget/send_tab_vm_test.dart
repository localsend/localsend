import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/model/persistence/favorite_device.dart';
import 'package:localsend_app/model/send_mode.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/pages/tabs/send_tab_vm.dart';
import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/http_provider.dart';
import 'package:localsend_app/provider/network/send_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:localsend_isolates/rust/api/cancel.dart';
import 'package:localsend_isolates/rust/api/http.dart';
import 'package:localsend_isolates/rust/api/model.dart' show PrepareUploadRequestDto, PrepareUploadResponseDto, ProtocolType;
import 'package:localsend_isolates/rust/frb_generated.dart';
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';

import '../mocks.mocks.dart';

class _SyncState extends Fake implements SyncState {}

class _Settings extends Fake implements SettingsState {
  @override
  final SendMode sendMode;

  _Settings({required this.sendMode});

  @override
  bool get createChecksums => false;

  @override
  List<String>? get networkWhitelist => null;

  @override
  List<String>? get networkBlacklist => null;
}

class _TestSettingsService extends SettingsService {
  _TestSettingsService(super.persistence);

  @override
  SettingsState init() => _Settings(sendMode: SendMode.multiple);

  @override
  Future<void> setSendMode(SendMode mode) async {
    state = _Settings(sendMode: mode);
  }
}

class _TestFavoritesService extends FavoritesService {
  _TestFavoritesService(super.persistence);

  @override
  List<FavoriteDevice> init() => const [];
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
  final canceledSessions = <String>[];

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

Device _createDevice({required String fingerprint}) {
  return Device(
    signalingId: null,
    ip: '192.168.1.2',
    version: '2.1',
    port: 53317,
    https: true,
    fingerprint: fingerprint,
    alias: 'Receiver',
    deviceModel: 'Desktop',
    deviceType: DeviceType.desktop,
    download: false,
    channels: [const HttpChannel(host: '192.168.1.2', port: 53317, https: true)],
  );
}

void main() {
  setUpAll(() {
    RustLib.initMock(api: _RustLibApi());
  });

  testWidgets('switching from multiple to single send mode keeps waiting sessions', (tester) async {
    final client = _HttpClient();
    final persistence = MockPersistenceService();
    when(persistence.getFavorites()).thenReturn([]);

    late Ref ref;
    late SendTabVm vm;
    late BuildContext capturedContext;

    await tester.pumpWidget(
      RefenaScope(
        overrides: [
          persistenceProvider.overrideWithValue(persistence),
          settingsProvider.overrideWithNotifier((_) => _TestSettingsService(persistence)),
          favoritesProvider.overrideWithNotifier((_) => _TestFavoritesService(persistence)),
          httpProvider.overrideWithBuilder((_) => _HttpClientCollection(client)),
          deviceFullInfoProvider.overrideWithBuilder((_) => _createDevice(fingerprint: 'self')),
          parentIsolateProvider.overrideWithReducer(
            notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
            reducer: {IsolateDiscoveryReportOutboundAction: null},
          ),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (context) {
              capturedContext = context;
              ref = context.ref;
              vm = context.ref.watch(sendTabVmProvider);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    final sessionFuture = ref
        .notifier(sendProvider)
        .startSession(
          target: _createDevice(fingerprint: 'target'),
          files: const [
            CrossFile(
              name: 'planet-count.txt',
              fileType: FileType.text,
              size: 21,
              thumbnail: null,
              asset: null,
              path: null,
              bytes: [84, 119, 101, 108, 118, 101],
              lastModified: null,
              lastAccessed: null,
            ),
          ],
          background: true,
        );

    await client.prepareUploadCalled.future;
    final sessionId = ref.read(sendProvider).keys.single;
    expect(ref.read(sendProvider)[sessionId]?.status, SessionStatus.waiting);

    await vm.onTapSendMode(capturedContext, SendMode.single);
    await tester.pump();

    expect(ref.read(settingsProvider).sendMode, SendMode.single);
    expect(ref.read(sendProvider).containsKey(sessionId), isTrue);
    expect(ref.read(sendProvider)[sessionId]?.status, SessionStatus.waiting);
    expect(client.canceledSessions, isEmpty);

    // Clean up pending session.
    ref.notifier(sendProvider).cancelSession(sessionId);
    client.prepareUploadResponse.complete(
      const PrepareUploadResult(
        statusCode: 200,
        response: PrepareUploadResponseDto(sessionId: 'remote-session', files: {}),
      ),
    );
    await sessionFuture;
  });
}
