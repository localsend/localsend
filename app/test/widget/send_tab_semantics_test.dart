import 'dart:ui' show SemanticsAction;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/send_mode.dart';
import 'package:localsend_app/model/state/nearby_devices_state.dart';
import 'package:localsend_app/pages/tabs/send_tab.dart';
import 'package:localsend_app/pages/tabs/send_tab_vm.dart';
import 'package:localsend_app/provider/animation_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:refena_flutter/refena_flutter.dart';

const _device = Device(
  signalingId: null,
  ip: '192.168.1.2',
  version: '2.1',
  port: 53317,
  https: true,
  fingerprint: 'abc',
  alias: 'Test Peer',
  deviceModel: null,
  deviceType: DeviceType.desktop,
  download: false,
  channels: [],
);

/// Holds one known device, so [SendTab] does not start a scan on init.
class _FakeNearbyDevices extends ReduxNotifier<NearbyDevicesState> implements NearbyDevicesService {
  @override
  NearbyDevicesState init() => const NearbyDevicesState(
    runningFavoriteScan: false,
    runningIps: {},
    devices: {'abc': _device},
    signalingDevices: {},
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Future<void> pumpSendTab(WidgetTester tester, {required List<String> localIps}) async {
    await tester.pumpWidget(
      RefenaScope(
        overrides: [
          tvProvider.overrideWithValue(false),
          animationProvider.overrideWithBuilder((ref) => false),
          nearbyDevicesProvider.overrideWithNotifier((ref) => _FakeNearbyDevices()),
          sendTabVmProvider.overrideWithBuilder(
            (ref) => SendTabVm(
              sendMode: SendMode.single,
              selectedFiles: const [],
              localIps: localIps,
              nearbyDevices: const [],
              favoriteDevices: const [],
              onTapAddress: (_) async {},
              onTapFavorite: (_) async {},
              onTapSendMode: (_, _) async {},
              onTapDevice: (_, _) async {},
              onTapDeviceMultiSend: (_, _) async {},
            ),
          ),
        ],
        child: TranslationProvider(
          child: const MaterialApp(home: Scaffold(body: SendTab())),
        ),
      ),
    );
    await tester.pump();
  }

  // VoiceOver on macOS does not read tooltips, so each icon-only button needs its own label.
  for (final ips in [
    ['192.168.1.10'],
    ['192.168.1.10', '10.0.0.5', '172.16.0.2', '192.168.2.10'],
  ]) {
    testWidgets('nearby devices buttons are labeled buttons (${ips.length} interface(s))', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpSendTab(tester, localIps: ips);

      for (final label in [t.sendTab.scan, t.sendTab.manualSending, t.dialogs.favoriteDialog.title, t.sendTab.sendMode]) {
        final node = tester.getSemantics(find.bySemanticsLabel(label));
        expect(node.label, label, reason: label);
        expect(node.flagsCollection.isButton, isTrue, reason: '$label should be a button');
        expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue, reason: '$label should be tappable');
        // The name is not also attached as a tooltip, which some screen readers would read twice.
        expect(node.tooltip, isEmpty, reason: label);
      }
      handle.dispose();
    });
  }
}
