import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/persistence/color_mode.dart';
import 'package:localsend_app/model/state/network_state.dart';
import 'package:localsend_app/model/state/server/server_state.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/pages/home_page.dart';
import 'package:localsend_app/pages/home_page_controller.dart';
import 'package:localsend_app/pages/tabs/receive_tab.dart';
import 'package:localsend_app/pages/tabs/settings_tab_controller.dart';
import 'package:localsend_app/pages/tabs/settings_tab_vm.dart';
import 'package:localsend_app/provider/animation_provider.dart';
import 'package:localsend_app/provider/local_ip_provider.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/device_info_result.dart';
import 'package:refena_flutter/refena_flutter.dart';

import '../mocks.mocks.dart';

class _Settings extends Fake implements SettingsState {
  @override
  String get alias => 'Test Device';

  @override
  bool get enableAnimations => false;

  @override
  bool get advancedSettings => false;

  @override
  int get port => 53317;

  @override
  int get discoveryTimeout => 500;

  @override
  String get multicastGroup => '224.0.0.167';

  @override
  ColorMode get colorMode => ColorMode.system;
}

class _TestSettingsService extends SettingsService {
  _TestSettingsService(super.persistence);

  @override
  SettingsState init() => _Settings();
}

class _TestLocalIpService extends LocalIpService {
  final List<String> localIps;

  _TestLocalIpService(super.settingsService, this.localIps);

  @override
  NetworkState init() => NetworkState(localIps: localIps, initialized: true);

  @override
  BaseReduxAction<ReduxNotifier<NetworkState>, NetworkState, dynamic>? get initialAction => null;
}

class _TestServerService extends ServerService {
  final ServerState? initialState;
  final Future<ServerState?> Function()? onStartServerFromSettings;
  int startFromSettingsCalls = 0;

  _TestServerService({
    this.initialState,
    this.onStartServerFromSettings,
  });

  @override
  ServerState? init() => initialState;

  @override
  Future<ServerState?> startServerFromSettings() async {
    startFromSettingsCalls++;
    if (onStartServerFromSettings != null) {
      return await onStartServerFromSettings!();
    }
    return null;
  }
}

class _FakeIsolateController extends Fake implements IsolateController {}

class _TestSettingsTabController extends SettingsTabController {
  _TestSettingsTabController({
    required super.settingsService,
    required super.serverNotifier,
    required super.localIpService,
  }) : super(
         isolateController: _FakeIsolateController(),
         initialDeviceInfo: DeviceInfoResult(
           deviceType: DeviceType.desktop,
           deviceModel: 'Test',
           androidSdkInt: null,
         ),
         supportsDynamicColors: false,
       );

  @override
  BaseReduxAction<ReduxNotifier<SettingsTabVm>, SettingsTabVm, dynamic>? get initialAction => null;
}

const _runningServerState = ServerState(
  alias: 'Test Device',
  port: 53317,
  https: true,
  session: null,
  web: null,
);

void main() {
  Future<({RefenaContainer container, _TestServerService serverService})> pumpReceiveTab(
    WidgetTester tester, {
    ServerState? serverState,
    String? serverStartError,
    List<String> localIps = const ['192.168.1.42'],
    Future<ServerState?> Function()? onStartServerFromSettings,
  }) async {
    final persistence = MockPersistenceService();
    final serverService = _TestServerService(
      initialState: serverState,
      onStartServerFromSettings: onStartServerFromSettings,
    );
    final container = RefenaContainer(
      overrides: [
        persistenceProvider.overrideWithValue(persistence),
        settingsProvider.overrideWithNotifier((_) => _TestSettingsService(persistence)),
        serverProvider.overrideWithNotifier((_) => serverService),
        serverStartErrorProvider.overrideWithInitialState((_) => serverStartError),
        localIpProvider.overrideWithNotifier((ref) => _TestLocalIpService(ref.notifier(settingsProvider), localIps)),
        animationProvider.overrideWithBuilder((_) => false),
        settingsTabControllerProvider.overrideWithNotifier(
          (ref) => _TestSettingsTabController(
            settingsService: ref.notifier(settingsProvider),
            serverNotifier: ref.notifier(serverProvider),
            localIpService: ref.notifier(localIpProvider),
          ),
        ),
      ],
    );

    await tester.pumpWidget(
      RefenaScope.withContainer(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: PageView(
              controller: container.read(homePageControllerProvider).controller,
              physics: const NeverScrollableScrollPhysics(),
              children: const [
                ReceiveTab(),
                SizedBox(),
                SizedBox(),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    return (container: container, serverService: serverService);
  }

  testWidgets('shows visual ID without offline error recovery when server is running', (tester) async {
    await pumpReceiveTab(
      tester,
      serverState: _runningServerState,
      localIps: const ['192.168.1.42'],
    );

    expect(find.text('#42'), findsOneWidget);
    expect(find.text(t.general.offline), findsNothing);
    expect(find.text(t.general.start), findsNothing);
    expect(find.text(t.general.settings), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows Offline without error recovery when server is stopped intentionally', (tester) async {
    await pumpReceiveTab(
      tester,
      serverState: null,
      serverStartError: null,
    );

    expect(find.text(t.general.offline), findsOneWidget);
    expect(find.text(t.general.start), findsNothing);
    expect(find.text(t.general.settings), findsNothing);
    expect(find.byIcon(Icons.refresh), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows error message and recovery actions without overflow on narrow viewport', (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const errorMessage = 'Failed to bind TCP listener on 0.0.0.0:53317: Address already in use (os error 98)';
    await pumpReceiveTab(
      tester,
      serverState: null,
      serverStartError: errorMessage,
    );

    expect(find.text(t.general.offline), findsOneWidget);
    expect(find.text(errorMessage), findsOneWidget);
    expect(find.text(t.general.start), findsOneWidget);
    expect(find.text(t.general.settings), findsOneWidget);
    expect(find.byIcon(Icons.refresh), findsOneWidget);
    expect(find.byIcon(Icons.settings), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Start button calls startServerFromSettings and prevents duplicate calls while in flight', (tester) async {
    final firstAttempt = Completer<ServerState?>();
    var attempt = 0;

    final (:serverService, container: _) = await pumpReceiveTab(
      tester,
      serverState: null,
      serverStartError: 'Port 53317 is already in use',
      onStartServerFromSettings: () {
        attempt++;
        if (attempt == 1) {
          return firstAttempt.future;
        }
        return Future<ServerState?>.value(null);
      },
    );

    await tester.tap(find.text(t.general.start));
    await tester.pump();

    expect(serverService.startFromSettingsCalls, 1);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byIcon(Icons.refresh), findsNothing);

    final disabledStartButton = tester.widget<ButtonStyleButton>(
      find.ancestor(
        of: find.text(t.general.start),
        matching: find.byWidgetPredicate((widget) => widget is ButtonStyleButton),
      ),
    );
    expect(disabledStartButton.onPressed, isNull);

    // Tapping again while the first attempt is still in flight must not trigger a second call.
    await tester.tap(find.text(t.general.start));
    await tester.pump();
    expect(serverService.startFromSettingsCalls, 1);

    firstAttempt.completeError(Exception('Port 53317 is already in use'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byIcon(Icons.refresh), findsOneWidget);

    await tester.tap(find.text(t.general.start));
    await tester.pumpAndSettle();
    expect(serverService.startFromSettingsCalls, 2);
  });

  testWidgets('Settings button enables advanced settings and switches to Settings tab', (tester) async {
    final (:container, serverService: _) = await pumpReceiveTab(
      tester,
      serverState: null,
      serverStartError: 'Port 53317 is already in use',
    );

    expect(container.read(settingsTabControllerProvider).advanced, isFalse);
    expect(container.read(homePageControllerProvider).currentTab, HomeTab.receive);

    await tester.tap(find.text(t.general.settings));
    await tester.pumpAndSettle();

    expect(container.read(settingsTabControllerProvider).advanced, isTrue);
    expect(container.read(homePageControllerProvider).currentTab, HomeTab.settings);
    expect(tester.takeException(), isNull);
  });
}
