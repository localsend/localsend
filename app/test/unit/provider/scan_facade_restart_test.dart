import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/model/persistence/favorite_device.dart';
import 'package:localsend_app/model/state/network_state.dart';
import 'package:localsend_app/model/state/server/server_state.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/local_ip_provider.dart';
import 'package:localsend_app/provider/logging/discovery_logs_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/network/scan_facade.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:refena_flutter/refena_flutter.dart';

import '../../mocks.mocks.dart';

class _SyncState extends Fake implements SyncState {}

class _FakeSettings extends Fake implements SettingsState {
  @override
  int get port => 53317;

  @override
  bool get https => true;
}

class _TestSettingsService extends SettingsService {
  _TestSettingsService(super.persistence);

  @override
  SettingsState init() => _FakeSettings();
}

class _TestFavoritesService extends FavoritesService {
  _TestFavoritesService(super.persistence);

  @override
  List<FavoriteDevice> init() => const [];
}

class _TestLocalIpService extends LocalIpService {
  final List<String> initialIps;

  _TestLocalIpService(super.settingsService, {required this.initialIps});

  @override
  NetworkState init() => NetworkState(localIps: initialIps, initialized: true);

  @override
  ReduxAction<LocalIpService, NetworkState>? get initialAction => null;
}

class _SetIpsAction extends ReduxAction<LocalIpService, NetworkState> {
  final List<String> ips;

  _SetIpsAction(this.ips);

  @override
  NetworkState reduce() => NetworkState(localIps: ips, initialized: true);
}

class _TestServerService extends ServerService {
  bool ensureRunningCalled = false;

  @override
  ServerState? init() => null;

  @override
  Future<void> ensureRunning() async {
    ensureRunningCalled = true;
  }
}

class _ActionObserver extends RefenaObserver {
  final void Function(Object action) onDispatched;

  _ActionObserver(this.onDispatched);

  @override
  void handleEvent(RefenaEvent event) {
    if (event is ActionDispatchedEvent) {
      onDispatched(event.action);
    }
  }
}

void main() {
  test('StartSmartScan awaits discovery restart completion before dispatching StartStagedScan', () async {
    final events = <String>[];
    final restartStream = StreamController<void>();
    addTearDown(restartStream.close);

    final persistence = MockPersistenceService();
    final settingsService = _TestSettingsService(persistence);
    final favoritesService = _TestFavoritesService(persistence);
    final serverService = _TestServerService();
    final localIpService = _TestLocalIpService(settingsService, initialIps: const ['192.168.1.10']);

    late final RefenaContainer container;
    container = RefenaContainer(
      observers: [
        _ActionObserver((action) {
          if (action is FetchLocalIpAction) {
            container.redux(localIpProvider).dispatch(_SetIpsAction(const ['192.168.2.20']));
          } else if (action is StartStagedScan) {
            events.add('staged:${action.interfaces.join(',')}');
          }
        }),
      ],
      overrides: [
        persistenceProvider.overrideWithValue(persistence),
        settingsProvider.overrideWithNotifier((ref) => settingsService),
        favoritesProvider.overrideWithNotifier((ref) => favoritesService),
        serverProvider.overrideWithNotifier((ref) => serverService),
        localIpProvider.overrideWithReducer(
          notifier: (ref) => localIpService,
          reducer: {FetchLocalIpAction: null},
        ),
        parentIsolateProvider.overrideWithReducer(
          notifier: (ref) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
          reducer: {
            IsolateDiscoveryRestartAction: (state) {
              events.add('restart');
              return (state, restartStream.stream);
            },
          },
        ),
        nearbyDevicesProvider.overrideWithReducer(
          notifier: (ref) => NearbyDevicesService(
            isolateController: ref.notifier(parentIsolateProvider),
            favoriteService: favoritesService,
            discoveryLogs: ref.notifier(discoveryLoggerProvider),
          ),
          reducer: {StartStagedScan: null},
        ),
      ],
    );
    addTearDown(container.disposeContainer);

    final scanFuture = container.global.dispatchAsync(StartSmartScan());

    await Future<void>.delayed(const Duration(milliseconds: 250));
    expect(events, ['restart']);

    await restartStream.close();
    await scanFuture.timeout(const Duration(seconds: 2));

    expect(events, ['restart', 'staged:192.168.2.20']);
    expect(serverService.ensureRunningCalled, isTrue);
  });

  test('StartSmartScan skips discovery restart when local IPs are unchanged', () async {
    final events = <String>[];

    final persistence = MockPersistenceService();
    final settingsService = _TestSettingsService(persistence);
    final favoritesService = _TestFavoritesService(persistence);
    final serverService = _TestServerService();
    final localIpService = _TestLocalIpService(settingsService, initialIps: const ['192.168.1.10']);

    final container = RefenaContainer(
      observers: [
        _ActionObserver((action) {
          if (action is StartStagedScan) {
            events.add('staged:${action.interfaces.join(',')}');
          }
        }),
      ],
      overrides: [
        persistenceProvider.overrideWithValue(persistence),
        settingsProvider.overrideWithNotifier((ref) => settingsService),
        favoritesProvider.overrideWithNotifier((ref) => favoritesService),
        serverProvider.overrideWithNotifier((ref) => serverService),
        localIpProvider.overrideWithReducer(
          notifier: (ref) => localIpService,
          reducer: {FetchLocalIpAction: null},
        ),
        parentIsolateProvider.overrideWithReducer(
          notifier: (ref) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
          reducer: {
            IsolateDiscoveryRestartAction: (state) {
              events.add('restart');
              return (state, const Stream<void>.empty());
            },
          },
        ),
        nearbyDevicesProvider.overrideWithReducer(
          notifier: (ref) => NearbyDevicesService(
            isolateController: ref.notifier(parentIsolateProvider),
            favoriteService: favoritesService,
            discoveryLogs: ref.notifier(discoveryLoggerProvider),
          ),
          reducer: {StartStagedScan: null},
        ),
      ],
    );
    addTearDown(container.disposeContainer);

    await container.global.dispatchAsync(StartSmartScan()).timeout(const Duration(seconds: 2));

    expect(events, ['staged:192.168.1.10']);
    expect(serverService.ensureRunningCalled, isFalse);
  });

  test('overlapping StartSmartScan waits for pending discovery restart before dispatching StartStagedScan', () async {
    final events = <String>[];
    final restartStream = StreamController<void>();
    addTearDown(restartStream.close);

    final persistence = MockPersistenceService();
    final settingsService = _TestSettingsService(persistence);
    final favoritesService = _TestFavoritesService(persistence);
    final serverService = _TestServerService();
    final localIpService = _TestLocalIpService(settingsService, initialIps: const ['192.168.1.10']);

    late final RefenaContainer container;
    container = RefenaContainer(
      observers: [
        _ActionObserver((action) {
          if (action is FetchLocalIpAction) {
            container.redux(localIpProvider).dispatch(_SetIpsAction(const ['192.168.2.20']));
          } else if (action is StartStagedScan) {
            events.add('staged:${action.interfaces.join(',')}');
          }
        }),
      ],
      overrides: [
        persistenceProvider.overrideWithValue(persistence),
        settingsProvider.overrideWithNotifier((ref) => settingsService),
        favoritesProvider.overrideWithNotifier((ref) => favoritesService),
        serverProvider.overrideWithNotifier((ref) => serverService),
        localIpProvider.overrideWithReducer(
          notifier: (ref) => localIpService,
          reducer: {FetchLocalIpAction: null},
        ),
        parentIsolateProvider.overrideWithReducer(
          notifier: (ref) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
          reducer: {
            IsolateDiscoveryRestartAction: (state) {
              events.add('restart');
              return (state, restartStream.stream);
            },
          },
        ),
        nearbyDevicesProvider.overrideWithReducer(
          notifier: (ref) => NearbyDevicesService(
            isolateController: ref.notifier(parentIsolateProvider),
            favoriteService: favoritesService,
            discoveryLogs: ref.notifier(discoveryLoggerProvider),
          ),
          reducer: {StartStagedScan: null},
        ),
      ],
    );
    addTearDown(container.disposeContainer);

    final scanA = container.global.dispatchAsync(StartSmartScan());
    await Future<void>.delayed(Duration.zero);
    expect(events, ['restart']);

    final scanB = container.global.dispatchAsync(StartSmartScan());
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(events, ['restart']);

    await restartStream.close();
    await Future.wait([scanA, scanB]).timeout(const Duration(seconds: 2));

    expect(events, ['restart', 'staged:192.168.2.20', 'staged:192.168.2.20']);
  });

  test('StartSmartScan restarts discovery when IPs changed earlier before scan started', () async {
    final events = <String>[];
    final restartStream = StreamController<void>();
    addTearDown(restartStream.close);

    final persistence = MockPersistenceService();
    final settingsService = _TestSettingsService(persistence);
    final favoritesService = _TestFavoritesService(persistence);
    final serverService = _TestServerService();
    final localIpService = _TestLocalIpService(settingsService, initialIps: const ['192.168.2.20']);
    localIpService.markDiscoveryRestartNeeded();

    final container = RefenaContainer(
      observers: [
        _ActionObserver((action) {
          if (action is StartStagedScan) {
            events.add('staged:${action.interfaces.join(',')}');
          }
        }),
      ],
      overrides: [
        persistenceProvider.overrideWithValue(persistence),
        settingsProvider.overrideWithNotifier((ref) => settingsService),
        favoritesProvider.overrideWithNotifier((ref) => favoritesService),
        serverProvider.overrideWithNotifier((ref) => serverService),
        localIpProvider.overrideWithReducer(
          notifier: (ref) => localIpService,
          reducer: {FetchLocalIpAction: null},
        ),
        parentIsolateProvider.overrideWithReducer(
          notifier: (ref) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
          reducer: {
            IsolateDiscoveryRestartAction: (state) {
              events.add('restart');
              return (state, restartStream.stream);
            },
          },
        ),
        nearbyDevicesProvider.overrideWithReducer(
          notifier: (ref) => NearbyDevicesService(
            isolateController: ref.notifier(parentIsolateProvider),
            favoriteService: favoritesService,
            discoveryLogs: ref.notifier(discoveryLoggerProvider),
          ),
          reducer: {StartStagedScan: null},
        ),
      ],
    );
    addTearDown(container.disposeContainer);

    final scanFuture = container.global.dispatchAsync(StartSmartScan());
    await Future<void>.delayed(Duration.zero);
    expect(events, ['restart']);

    await restartStream.close();
    await scanFuture.timeout(const Duration(seconds: 2));

    expect(events, ['restart', 'staged:192.168.2.20']);
    expect(serverService.ensureRunningCalled, isTrue);
  });

  test('StartSmartScan re-runs discovery restart when IP changes during an active restart', () async {
    final events = <String>[];
    final restartStreams = [StreamController<void>(), StreamController<void>()];
    for (final s in restartStreams) {
      addTearDown(s.close);
    }
    var restartIndex = 0;

    final persistence = MockPersistenceService();
    final settingsService = _TestSettingsService(persistence);
    final favoritesService = _TestFavoritesService(persistence);
    final serverService = _TestServerService();
    final localIpService = _TestLocalIpService(settingsService, initialIps: const ['192.168.1.10']);

    late final RefenaContainer container;
    container = RefenaContainer(
      observers: [
        _ActionObserver((action) {
          if (action is FetchLocalIpAction) {
            container.redux(localIpProvider).dispatch(_SetIpsAction(const ['192.168.2.20']));
          } else if (action is StartStagedScan) {
            events.add('staged:${action.interfaces.join(',')}');
          }
        }),
      ],
      overrides: [
        persistenceProvider.overrideWithValue(persistence),
        settingsProvider.overrideWithNotifier((ref) => settingsService),
        favoritesProvider.overrideWithNotifier((ref) => favoritesService),
        serverProvider.overrideWithNotifier((ref) => serverService),
        localIpProvider.overrideWithReducer(
          notifier: (ref) => localIpService,
          reducer: {FetchLocalIpAction: null},
        ),
        parentIsolateProvider.overrideWithReducer(
          notifier: (ref) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
          reducer: {
            IsolateDiscoveryRestartAction: (state) {
              final idx = restartIndex++;
              events.add('restart-$idx');
              return (state, restartStreams[idx].stream);
            },
          },
        ),
        nearbyDevicesProvider.overrideWithReducer(
          notifier: (ref) => NearbyDevicesService(
            isolateController: ref.notifier(parentIsolateProvider),
            favoriteService: favoritesService,
            discoveryLogs: ref.notifier(discoveryLoggerProvider),
          ),
          reducer: {StartStagedScan: null},
        ),
      ],
    );
    addTearDown(container.disposeContainer);

    final scanFuture = container.global.dispatchAsync(StartSmartScan());
    await Future<void>.delayed(Duration.zero);
    expect(events, ['restart-0']);

    container.redux(localIpProvider).dispatch(_SetIpsAction(const ['192.168.3.30']));
    localIpService.markDiscoveryRestartNeeded();

    await restartStreams[0].close();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(events, ['restart-0', 'restart-1']);

    await restartStreams[1].close();
    await scanFuture.timeout(const Duration(seconds: 2));

    expect(events, ['restart-0', 'restart-1', 'staged:192.168.3.30']);
  });
}
