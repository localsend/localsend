import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_app/widget/list_tile/device_list_tile.dart';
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
  deviceModel: 'Linux',
  deviceType: DeviceType.desktop,
  download: false,
  channels: [],
);

void main() {
  Future<void> pumpTile(WidgetTester tester, Widget tile) async {
    await tester.pumpWidget(
      RefenaScope(
        overrides: [tvProvider.overrideWithValue(false)],
        child: TranslationProvider(
          child: MaterialApp(home: Scaffold(body: tile)),
        ),
      ),
    );
  }

  testWidgets('a tappable device tile is announced as a button', (tester) async {
    final handle = tester.ensureSemantics();
    var taps = 0;
    await pumpTile(tester, DeviceListTile(device: _device, onTap: () => taps++));

    final node = tester.getSemantics(find.bySemanticsLabel(RegExp('Test Peer')));
    expect(node.flagsCollection.isButton, isTrue);
    expect(node.label, contains('HTTPS'));
    expect(node.label, contains('Linux'));

    await tester.tap(find.text('Test Peer'));
    expect(taps, 1);
    handle.dispose();
  });

  testWidgets('a tile without onTap is not announced as a button', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpTile(tester, const DeviceListTile(device: _device, info: 'Sending'));

    final node = tester.getSemantics(find.bySemanticsLabel(RegExp('Test Peer')));
    expect(node.flagsCollection.isButton, isFalse);
    handle.dispose();
  });

  testWidgets('the favorite mark is spoken', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpTile(tester, DeviceListTile(device: _device, isFavorite: true, onTap: () {}));

    final node = tester.getSemantics(find.bySemanticsLabel(RegExp('Test Peer')));
    expect(node.label, contains(t.deviceDetailsPage.favorite));
    handle.dispose();
  });
}
