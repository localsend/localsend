import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/state/peer_link_state.dart';
import 'package:localsend_app/provider/network/peer_link_provider.dart';
import 'package:localsend_app/provider/selection/selected_sending_files_provider.dart';
import 'package:localsend_app/widget/dialogs/connect_request_dialog.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:refena_flutter/refena_flutter.dart';

class _TestPeerLinkNotifier extends PeerLinkNotifier {
  final PeerLinkState _initial;

  _TestPeerLinkNotifier(this._initial);

  @override
  PeerLinkState init() => _initial;
}

Device _makeDevice({
  String alias = 'Pixel 8',
  String fingerprint = 'ABC123',
  String? ip = '192.168.1.42',
}) {
  return Device(
    signalingId: null,
    ip: ip,
    version: '2.2',
    port: 53317,
    https: true,
    fingerprint: fingerprint,
    alias: alias,
    deviceModel: 'Pixel',
    deviceType: DeviceType.mobile,
    download: false,
    channels: const [],
  );
}

void main() {
  group('PeerLinkState', () {
    test('initial state does not auto-connect', () {
      const state = PeerLinkState.initial;
      expect(state.mode, SendTabMode.normal);
      expect(state.connectedDevice, isNull);
      expect(state.connectingDevice, isNull);
      expect(state.clipboardSyncEnabled, isTrue);
      expect(state.lastSyncStatus, isNull);
    });

    test('copyWith connects and cleanly clears on disconnect', () {
      final device = _makeDevice();
      final connecting = PeerLinkState.initial.copyWith(
        mode: SendTabMode.connect,
        connectingDevice: device,
      );
      expect(connecting.mode, SendTabMode.connect);
      expect(connecting.connectingDevice?.fingerprint, 'ABC123');

      final connected = connecting.copyWith(
        connectedDevice: device,
        clearConnectingDevice: true,
        lastSyncStatus: 'Connected to Pixel 8',
      );
      expect(connected.connectedDevice?.alias, 'Pixel 8');
      expect(connected.connectingDevice, isNull);
      expect(connected.lastSyncStatus, 'Connected to Pixel 8');

      final disconnected = connected.copyWith(
        clearConnectedDevice: true,
        clearLastSyncStatus: true,
      );
      expect(disconnected.connectedDevice, isNull);
      expect(disconnected.lastSyncStatus, isNull);
    });

    test('RemoveSelectionFromIndexAction removes only newly appended items', () {
      final service = ReduxNotifier.test(
        redux: SelectedSendingFilesNotifier(),
      );
      service.dispatch(AddMessageAction(message: 'queued'));
      service.dispatch(AddMessageAction(message: 'shared-1'));
      service.dispatch(AddMessageAction(message: 'shared-2'));
      expect(service.state.length, 3);

      service.dispatch(RemoveSelectionFromIndexAction(1));
      expect(service.state.length, 1);

      service.dispatch(RemoveSelectionFromIndexAction(0));
      expect(service.state, isEmpty);
    });

    test('takeAddedSelectionIfConnected detaches added items only when connected in connect mode', () {
      TestWidgetsFlutterBinding.ensureInitialized();
      final disconnectedContainer = RefenaContainer();

      disconnectedContainer.redux(selectedSendingFilesProvider).dispatch(AddMessageAction(message: 'queued'));
      const beforeCount = 1;
      disconnectedContainer.redux(selectedSendingFilesProvider).dispatch(AddMessageAction(message: 'shared'));

      final disconnectedNotifier = disconnectedContainer.notifier(peerLinkProvider);
      expect(disconnectedNotifier.takeAddedSelectionIfConnected(beforeCount), isEmpty);
      expect(disconnectedContainer.read(selectedSendingFilesProvider).length, 2);

      final connectedContainer = RefenaContainer(
        overrides: [
          peerLinkProvider.overrideWithNotifier(
            (_) => _TestPeerLinkNotifier(
              PeerLinkState.initial.copyWith(
                mode: SendTabMode.connect,
                connectedDevice: _makeDevice(),
              ),
            ),
          ),
        ],
      );

      connectedContainer.redux(selectedSendingFilesProvider).dispatch(AddMessageAction(message: 'queued'));
      connectedContainer.redux(selectedSendingFilesProvider).dispatch(AddMessageAction(message: 'shared'));

      final added = connectedContainer.notifier(peerLinkProvider).takeAddedSelectionIfConnected(beforeCount);
      expect(added.length, 1);
      expect(connectedContainer.read(selectedSendingFilesProvider).length, 1);
    });

    test('isConnectedTargetActive and onServerHttpsChanged enforce peer identity and HTTPS', () {
      TestWidgetsFlutterBinding.ensureInitialized();
      final originalPeer = _makeDevice(fingerprint: 'PEER_P');
      final otherPeer = _makeDevice(alias: 'Other', fingerprint: 'PEER_Q');

      final container = RefenaContainer(
        overrides: [
          peerLinkProvider.overrideWithNotifier(
            (_) => _TestPeerLinkNotifier(
              PeerLinkState.initial.copyWith(
                mode: SendTabMode.connect,
                connectedDevice: originalPeer,
              ),
            ),
          ),
        ],
      );

      final notifier = container.notifier(peerLinkProvider);
      expect(notifier.isConnectedTargetActive(originalPeer), isTrue);
      expect(notifier.isConnectedTargetActive(otherPeer), isFalse);

      notifier.onServerHttpsChanged(false);
      expect(container.read(peerLinkProvider).connectedDevice, isNull);
      expect(notifier.isConnectedTargetActive(originalPeer), isFalse);
    });

    test('AddCrossFilesAction appends without removing unrelated normal selection', () {
      final service = ReduxNotifier.test(
        redux: SelectedSendingFilesNotifier(),
      );
      service.dispatch(AddMessageAction(message: 'normal-item'));
      service.dispatch(AddCrossFilesAction([createMessageCrossFile('immediate-batch')]));
      expect(service.state.length, 2);
    });
  });

  group('ConnectRequestDialog', () {
    testWidgets('returns accepted with favorite choice', (tester) async {
      ConnectRequestDecision? decision;
      final device = _makeDevice();

      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      decision = await showDialog<ConnectRequestDecision>(
                        context: context,
                        builder: (_) => ConnectRequestDialog(
                          device: device,
                          isAlreadyFavorite: false,
                        ),
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Pixel 8 (192.168.1.42)'), findsOneWidget);
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();

      expect(decision?.accepted, isTrue);
      expect(decision?.addToFavorites, isTrue);
    });

    testWidgets('returns declined when Decline is tapped', (tester) async {
      ConnectRequestDecision? decision;
      final device = _makeDevice();

      await tester.pumpWidget(
        TranslationProvider(
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      decision = await showDialog<ConnectRequestDecision>(
                        context: context,
                        builder: (_) => ConnectRequestDialog(
                          device: device,
                          isAlreadyFavorite: true,
                        ),
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('Add to Favorites'), findsNothing);
      await tester.tap(find.text('Decline'));
      await tester.pumpAndSettle();

      expect(decision?.accepted, isFalse);
      expect(decision?.addToFavorites, isFalse);
    });
  });
}
