import 'dart:async';
import 'dart:io';

import 'package:localsend_app/model/state/server/web_share_state.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/device_info_result.dart';
import 'package:localsend_isolates/model/dto/multicast_dto.dart';
import 'package:localsend_isolates/model/stored_security_context.dart';
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:test/test.dart';

import '../../mocks.mocks.dart';

class _Settings extends Fake implements SettingsState {
  @override
  String get alias => 'Test Device';

  @override
  int get port => 53317;

  @override
  bool get https => true;

  @override
  String? get receivePin => null;

  @override
  bool get verifyChecksums => false;

  @override
  String get showToken => 'test-token';
}

class _TestSettingsService extends SettingsService {
  _TestSettingsService(super.persistence);

  @override
  SettingsState init() => _Settings();
}

class _ActionRecorder extends RefenaObserver {
  final List<String> actions = [];

  @override
  void handleEvent(RefenaEvent event) {
    if (event is ActionDispatchedEvent) {
      if (event.action is IsolateHttpServerStartAction) {
        actions.add('start');
      } else if (event.action is IsolateHttpServerStopAction) {
        actions.add('stop');
      } else if (event.action is IsolateDiscoveryRestartAction) {
        actions.add('discovery_restart');
      }
    }
  }
}

SyncState _createSyncState() {
  return SyncState(
    rootIsolateToken: const Object(),
    securityContext: const StoredSecurityContext(
      privateKey: '',
      publicKey: '',
      certificate: '',
      certificateHash: '',
    ),
    deviceInfo: DeviceInfoResult(
      deviceType: DeviceType.desktop,
      deviceModel: 'Test',
      androidSdkInt: null,
    ),
    alias: 'Test Device',
    port: 53317,
    networkWhitelist: null,
    networkBlacklist: null,
    protocol: ProtocolType.https,
    multicastGroup: '224.0.0.167',
    discoveryTimeout: 500,
    serverRunning: false,
    download: false,
  );
}

RefenaContainer _createContainer({
  required Stream<HttpServerEvent> Function() onStart,
  _ActionRecorder? recorder,
  Duration? startTimeout,
}) {
  final persistence = MockPersistenceService();
  return RefenaContainer(
    // Refena 3.5.0 only invokes NotifierProvider.onChanged when an observer is attached.
    observers: [recorder ?? _ActionRecorder()],
    overrides: [
      persistenceProvider.overrideWithValue(persistence),
      settingsProvider.overrideWithNotifier((_) => _TestSettingsService(persistence)),
      if (startTimeout != null) serverProvider.overrideWithNotifier((_) => ServerService(startTimeout: startTimeout)),
      parentIsolateProvider.overrideWithReducer(
        notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_createSyncState())),
        reducer: {
          IsolateHttpServerStartAction: (state) => (state, onStart()),
          // Null override returns immediately without running the real async reducer
          // (Refena 3.5.0 falls through to the original AsyncReduxAction for non-null overrides).
          IsolateHttpServerStopAction: null,
          IsolateDiscoveryRestartAction: null,
        },
      ),
    ],
  );
}

void main() {
  test('Should serialize concurrent startServer calls and only start once', () async {
    int startCount = 0;
    final startDispatched = Completer<void>();
    final controller = StreamController<HttpServerEvent>();
    addTearDown(controller.close);

    final ref = _createContainer(
      onStart: () {
        startCount++;
        if (!startDispatched.isCompleted) {
          startDispatched.complete();
        }
        return controller.stream;
      },
    );
    addTearDown(ref.disposeContainer);

    final first = ref.notifier(serverProvider).startServer(alias: 'First', port: 53317, https: true);
    final second = ref.notifier(serverProvider).startServer(alias: 'Second', port: 53317, https: true);

    await startDispatched.future;
    await Future<void>.delayed(Duration.zero);
    expect(startCount, 1);

    controller.add(HttpServerStartedEvent());
    final results = await Future.wait([first, second]);

    expect(startCount, 1);
    expect(results[0], isNotNull);
    expect(results[0]!.alias, 'First');
    expect(results[1], isNull);
    expect(ref.read(serverProvider)?.alias, 'First');
    expect(ref.read(parentIsolateProvider).syncState.serverRunning, isTrue);
    expect(ref.read(serverStartErrorProvider), isNull);
  });

  test('Should record error and reset sync state when startServer fails', () async {
    final ref = _createContainer(
      onStart: () => Stream<HttpServerEvent>.error('Address already in use'),
    );
    addTearDown(ref.disposeContainer);

    await expectLater(
      ref.notifier(serverProvider).startServer(alias: 'Test', port: 53317, https: true),
      throwsA('Address already in use'),
    );

    expect(ref.read(serverProvider), isNull);
    expect(ref.read(serverStartErrorProvider), 'Address already in use');
    expect(ref.read(parentIsolateProvider).syncState.serverRunning, isFalse);
  });

  test('Should clear serverStartErrorProvider on a subsequent successful startServer', () async {
    final controller = StreamController<HttpServerEvent>();
    addTearDown(controller.close);

    int attempt = 0;
    final ref = _createContainer(
      onStart: () {
        attempt++;
        if (attempt == 1) {
          return Stream<HttpServerEvent>.error('Address already in use');
        }
        controller.add(HttpServerStartedEvent());
        return controller.stream;
      },
    );
    addTearDown(ref.disposeContainer);

    await expectLater(
      ref.notifier(serverProvider).startServer(alias: 'Test', port: 53317, https: true),
      throwsA('Address already in use'),
    );
    expect(ref.read(serverStartErrorProvider), 'Address already in use');
    expect(ref.read(serverProvider), isNull);

    final state = await ref.notifier(serverProvider).startServer(alias: 'Test', port: 53318, https: true);

    expect(state, isNotNull);
    expect(state!.port, 53318);
    expect(ref.read(serverProvider)?.port, 53318);
    expect(ref.read(serverStartErrorProvider), isNull);
    expect(ref.read(parentIsolateProvider).syncState.serverRunning, isTrue);
  });

  test('Should clear serverStartErrorProvider and reset serverProvider on stopServer', () async {
    final controller = StreamController<HttpServerEvent>();
    addTearDown(controller.close);

    int attempt = 0;
    final ref = _createContainer(
      onStart: () {
        attempt++;
        if (attempt == 1) {
          return Stream<HttpServerEvent>.error('Address already in use');
        }
        controller.add(HttpServerStartedEvent());
        return controller.stream;
      },
    );
    addTearDown(ref.disposeContainer);

    await expectLater(
      ref.notifier(serverProvider).startServer(alias: 'Test', port: 53317, https: true),
      throwsA('Address already in use'),
    );
    expect(ref.read(serverStartErrorProvider), 'Address already in use');

    await ref.notifier(serverProvider).stopServer();
    expect(ref.read(serverStartErrorProvider), isNull);
    expect(ref.read(serverProvider), isNull);

    await ref.notifier(serverProvider).startServer(alias: 'Test', port: 53317, https: true);
    expect(ref.read(serverProvider), isNotNull);
    expect(ref.read(parentIsolateProvider).syncState.serverRunning, isTrue);

    await ref.notifier(serverProvider).stopServer();
    expect(ref.read(serverProvider), isNull);
    expect(ref.read(serverStartErrorProvider), isNull);
    expect(ref.read(parentIsolateProvider).syncState.serverRunning, isFalse);
  });

  test('Should run concurrent restartServer and startServer sequentially without interleaving', () async {
    final recorder = _ActionRecorder();
    final initialController = StreamController<HttpServerEvent>();
    final restartedController = StreamController<HttpServerEvent>();
    addTearDown(initialController.close);
    addTearDown(restartedController.close);

    final restartStartDispatched = Completer<void>();
    int startCalls = 0;

    final ref = _createContainer(
      recorder: recorder,
      onStart: () {
        startCalls++;
        if (startCalls == 1) {
          initialController.add(HttpServerStartedEvent());
          return initialController.stream;
        }
        if (!restartStartDispatched.isCompleted) {
          restartStartDispatched.complete();
        }
        return restartedController.stream;
      },
    );
    addTearDown(ref.disposeContainer);

    await ref.notifier(serverProvider).startServer(alias: 'Test Device', port: 53317, https: true);
    expect(recorder.actions, ['start']);
    recorder.actions.clear();

    final restartFuture = ref.notifier(serverProvider).restartServer(alias: 'Restarted', port: 53318, https: false);
    final startFuture = ref.notifier(serverProvider).startServer(alias: 'Concurrent', port: 53319, https: true);

    await restartStartDispatched.future;
    await Future<void>.delayed(Duration.zero);

    // While restartServer is between stop and start completion, startServer must stay queued.
    expect(ref.read(serverProvider), isNull);
    expect(recorder.actions, ['stop', 'start']);

    restartedController.add(HttpServerStartedEvent());
    final restartedState = await restartFuture;
    final concurrentStartState = await startFuture;

    expect(restartedState?.alias, 'Restarted');
    expect(restartedState?.port, 53318);
    expect(restartedState?.https, isFalse);
    expect(concurrentStartState, isNull);
    expect(recorder.actions, ['stop', 'start', 'discovery_restart']);
    expect(ref.read(serverProvider)?.alias, 'Restarted');
    expect(ref.read(serverProvider)?.port, 53318);
    expect(ref.read(serverProvider)?.https, isFalse);
    expect(ref.read(parentIsolateProvider).syncState.serverRunning, isTrue);
    expect(ref.read(parentIsolateProvider).syncState.alias, 'Restarted');
    expect(ref.read(parentIsolateProvider).syncState.port, 53318);
    expect(ref.read(parentIsolateProvider).syncState.protocol, ProtocolType.http);
  });

  test('Should skip stale probe recovery when a replacement server is already running', () async {
    final recorder = _ActionRecorder();
    final initialController = StreamController<HttpServerEvent>();
    final replacementController = StreamController<HttpServerEvent>();
    addTearDown(initialController.close);
    addTearDown(replacementController.close);

    // Reserve and immediately release a loopback port so ensureRunning()'s probe fails deterministically.
    final tempSocket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final closedPort = tempSocket.port;
    await tempSocket.close();

    final replacementDispatched = Completer<void>();
    int startCalls = 0;

    final ref = _createContainer(
      recorder: recorder,
      onStart: () {
        startCalls++;
        if (startCalls == 1) {
          initialController.add(HttpServerStartedEvent());
          return initialController.stream;
        }
        if (!replacementDispatched.isCompleted) {
          replacementDispatched.complete();
        }
        return replacementController.stream;
      },
    );
    addTearDown(ref.disposeContainer);

    await ref.notifier(serverProvider).startServer(alias: 'Initial', port: closedPort, https: true);
    recorder.actions.clear();

    // Start the probe against generation 1, then immediately replace the server with generation 2.
    final probeFuture = ref.notifier(serverProvider).ensureRunning();
    final restartFuture = ref.notifier(serverProvider).restartServer(alias: 'Replacement', port: 53318, https: true);

    await replacementDispatched.future;
    replacementController.add(HttpServerStartedEvent());

    await restartFuture;
    await probeFuture;

    expect(startCalls, 2);
    expect(recorder.actions, ['stop', 'start', 'discovery_restart']);
    expect(ref.read(serverProvider)?.alias, 'Replacement');
    expect(ref.read(serverProvider)?.port, 53318);
    expect(ref.read(parentIsolateProvider).syncState.serverRunning, isTrue);
  });

  test('Should record error and reset sync state when IsolateHttpServerStartAction throws', () async {
    final ref = _createContainer(
      onStart: () => throw StateError('httpServer is not initialized'),
    );
    addTearDown(ref.disposeContainer);

    await expectLater(
      ref.notifier(serverProvider).startServer(alias: 'Test', port: 53317, https: true),
      throwsA(isA<StateError>()),
    );

    expect(ref.read(serverProvider), isNull);
    expect(ref.read(serverStartErrorProvider), contains('httpServer is not initialized'));
    expect(ref.read(parentIsolateProvider).syncState.serverRunning, isFalse);
  });

  test('Should restart discovery only when retry succeeds with a changed endpoint', () async {
    final recorder = _ActionRecorder();
    final controller1 = StreamController<HttpServerEvent>();
    final controller2 = StreamController<HttpServerEvent>();
    addTearDown(controller1.close);
    addTearDown(controller2.close);

    int attempt = 0;
    final ref = _createContainer(
      recorder: recorder,
      onStart: () {
        attempt++;
        if (attempt == 1) {
          return Stream<HttpServerEvent>.error('Address already in use');
        }
        if (attempt == 2) {
          controller1.add(HttpServerStartedEvent());
          return controller1.stream;
        }
        controller2.add(HttpServerStartedEvent());
        return controller2.stream;
      },
    );
    addTearDown(ref.disposeContainer);

    // Boot failure on default endpoint (Test Device, 53317, https).
    await expectLater(
      ref.notifier(serverProvider).startServer(alias: 'Test Device', port: 53317, https: true),
      throwsA('Address already in use'),
    );
    recorder.actions.clear();

    // Retrying on the unchanged endpoint should not restart discovery.
    await ref.notifier(serverProvider).startServer(alias: 'Test Device', port: 53317, https: true);
    expect(recorder.actions, ['start']);
    recorder.actions.clear();

    // Stopping and starting on a new port must restart discovery so peers get the new port.
    await ref.notifier(serverProvider).stopServer();
    recorder.actions.clear();

    await ref.notifier(serverProvider).startServer(alias: 'Test Device', port: 53318, https: true);
    expect(recorder.actions, ['start', 'discovery_restart']);
    expect(ref.read(serverProvider)?.port, 53318);
  });

  test('Should time out a hung server start and keep subsequent lifecycle operations unblocked', () async {
    final hungController = StreamController<HttpServerEvent>();
    final healthyController = StreamController<HttpServerEvent>();
    addTearDown(hungController.close);
    addTearDown(healthyController.close);

    final recorder = _ActionRecorder();
    int attempt = 0;
    final ref = _createContainer(
      recorder: recorder,
      startTimeout: const Duration(milliseconds: 50),
      onStart: () {
        attempt++;
        if (attempt == 1) {
          return hungController.stream;
        }
        healthyController.add(HttpServerStartedEvent());
        return healthyController.stream;
      },
    );
    addTearDown(ref.disposeContainer);

    await expectLater(
      ref.notifier(serverProvider).startServer(alias: 'Test Device', port: 53317, https: true),
      throwsA(isA<TimeoutException>()),
    );
    expect(ref.read(serverProvider), isNull);
    expect(ref.read(serverStartErrorProvider), contains('TimeoutException'));
    expect(ref.read(parentIsolateProvider).syncState.serverRunning, isFalse);
    expect(recorder.actions, ['start', 'stop']);

    // Queue must not stay wedged after the timeout.
    final recovered = await ref.notifier(serverProvider).startServer(alias: 'Test Device', port: 53317, https: true);
    expect(recovered, isNotNull);
    expect(ref.read(serverStartErrorProvider), isNull);
  });

  test('Should skip discovery restart on Web Share start and refresh when restoring normal receive', () async {
    final recorder = _ActionRecorder();
    final webController = StreamController<HttpServerEvent>();
    final restoredController = StreamController<HttpServerEvent>();
    addTearDown(webController.close);
    addTearDown(restoredController.close);

    int startCalls = 0;
    final ref = _createContainer(
      recorder: recorder,
      onStart: () {
        startCalls++;
        if (startCalls == 1) {
          webController.add(HttpServerStartedEvent());
          return webController.stream;
        }
        restoredController.add(HttpServerStartedEvent());
        return restoredController.stream;
      },
    );
    addTearDown(ref.disposeContainer);

    await ref
        .notifier(serverProvider)
        .startServer(
          alias: 'Test Device',
          port: 53317,
          https: false,
          web: const WebShareUpload(pin: null),
        );

    expect(recorder.actions, ['start']);
    expect(ref.read(serverProvider)?.https, isFalse);

    recorder.actions.clear();
    await ref.notifier(serverProvider).restartServerFromSettings();

    expect(recorder.actions, ['stop', 'start', 'discovery_restart']);
    expect(ref.read(serverProvider)?.https, isTrue);
  });

  test('Should report error if server event stream closes before emitting started', () async {
    final ref = _createContainer(
      onStart: () => const Stream<HttpServerEvent>.empty(),
    );
    addTearDown(ref.disposeContainer);

    await expectLater(
      ref.notifier(serverProvider).startServer(alias: 'Test Device', port: 53317, https: true),
      throwsA(isA<StateError>()),
    );
    expect(ref.read(serverProvider), isNull);
    expect(ref.read(serverStartErrorProvider), contains('closed before starting'));
    expect(ref.read(parentIsolateProvider).syncState.serverRunning, isFalse);
  });
}
