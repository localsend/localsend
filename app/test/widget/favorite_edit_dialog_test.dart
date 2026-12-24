import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/persistence/favorite_device.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/http_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/widget/dialogs/favorite_edit_dialog.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/rust/api/http.dart';
import 'package:localsend_isolates/rust/api/model.dart' as rust;
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';

import '../mocks.mocks.dart';

class _Settings extends Fake implements SettingsState {
  @override
  bool get https => false;

  @override
  int get port => 53317;
}

class _TestSettingsService extends SettingsService {
  _TestSettingsService(super.persistence, this.testState);

  final SettingsState testState;

  @override
  SettingsState init() => testState;
}

class _SyncState extends Fake implements SyncState {}

/// Answers every register request with [certFingerprint] as the presented certificate and [claimedFingerprint] in the body.
class _AnsweringClient extends Mock implements RsHttpClient {
  _AnsweringClient({required this.certFingerprint, required this.claimedFingerprint});

  final String? certFingerprint;
  final String claimedFingerprint;

  @override
  Future<ResultWithPublicKeyRegisterResponseDto> register({
    required rust.ProtocolType protocol,
    required String ip,
    required int port,
    required rust.RegisterDto payload,
  }) async {
    return ResultWithPublicKeyRegisterResponseDto(
      certFingerprint: certFingerprint,
      body: rust.RegisterResponseDto(alias: 'Answering device', version: '2.1', token: claimedFingerprint, hasWebInterface: false),
    );
  }
}

/// Hands out the same client pinned and unpinned and records the pins, as the real clients need the native library.
class _Http extends HttpClientCollection {
  _Http(RsHttpClient client) : super(privateKey: '', certificate: '', discovery: client);

  final pins = <String>[];

  @override
  RsHttpClient pinnedTo(String fingerprint) {
    pins.add(fingerprint);
    return discovery;
  }
}

Device _device(String fingerprint) {
  return Device(
    signalingId: null,
    ip: '192.168.1.2',
    version: '2.1',
    port: 53317,
    alias: 'Nearby device',
    https: false,
    fingerprint: fingerprint,
    deviceModel: null,
    deviceType: DeviceType.desktop,
    download: false,
    channels: const [],
  );
}

const _favorite = FavoriteDevice(
  id: 'device-id',
  fingerprint: 'fingerprint',
  ip: '192.168.1.2',
  port: 53317,
  alias: 'Nearby device',
);

void main() {
  late MockPersistenceService persistence;

  setUp(() {
    persistence = MockPersistenceService();
    when(persistence.getFavorites()).thenReturn([_favorite]);
    when(persistence.setFavorites(any)).thenAnswer((_) async {});
  });

  Future<void> pumpEditor(WidgetTester tester, {FavoriteDevice favorite = _favorite}) async {
    await tester.pumpWidget(
      RefenaScope(
        overrides: [
          persistenceProvider.overrideWithValue(persistence),
          parentIsolateProvider.overrideWithNotifier((_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState()))),
        ],
        child: MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => FavoriteEditDialog(favorite: favorite),
              ),
              child: const Text('Edit favorite'),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> openEditor(WidgetTester tester) async {
    await tester.tap(find.text('Edit favorite'));
    await tester.pumpAndSettle();
  }

  testWidgets('rejects invalid ports and saves a corrected port', (tester) async {
    await pumpEditor(tester);
    await openEditor(tester);

    final portField = find.byType(TextFormField).at(2);
    final confirm = find.byType(FilledButton);
    final error = find.text(t.dialogs.favoriteEditDialog.invalidPort);
    for (final port in ['abc', '0', '65536', '']) {
      await tester.enterText(portField, port);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(error, findsOneWidget);
      verifyNever(persistence.setFavorites(any));
    }

    for (final port in [1, 65535]) {
      await tester.enterText(portField, '$port');
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(FavoriteEditDialog), findsNothing);
      verify(persistence.setFavorites([_favorite.copyWith(port: port)])).called(1);
      await openEditor(tester);
      expect(error, findsNothing);
    }
  });

  testWidgets('saving a favorite closes the editor', (tester) async {
    await pumpEditor(tester);
    await openEditor(tester);

    await tester.enterText(find.byType(TextFormField).first, 'Changed');
    await tester.tap(find.text(t.general.confirm));
    await tester.pumpAndSettle();

    verify(persistence.setFavorites(argThat(predicate<List<FavoriteDevice>>((devices) => devices.single.alias == 'Changed')))).called(1);
    expect(find.byType(FavoriteEditDialog), findsNothing);
    expect(find.text('Edit favorite'), findsOneWidget);
  });

  /// Lets the device of [_favorite] show up on the network under [alias].
  Future<void> discoverFavorite(WidgetTester tester, String alias) async {
    final ref = tester.element(find.text('Edit favorite')).ref;
    await ref.redux(nearbyDevicesProvider).dispatchAsync(RegisterDeviceAction(_device(_favorite.fingerprint).copyWith(alias: alias)));
  }

  FavoriteDevice savedFavorite(WidgetTester tester) => tester.element(find.text('Edit favorite')).ref.read(favoritesProvider).single;

  testWidgets('only a changed name becomes a custom name', (tester) async {
    // Device names can have surrounding spaces.
    final spaced = _favorite.copyWith(alias: 'Nearby device ');
    when(persistence.getFavorites()).thenReturn([spaced]);
    await pumpEditor(tester, favorite: spaced);

    await openEditor(tester);
    await tester.tap(find.text(t.general.confirm));
    await tester.pumpAndSettle();
    expect(savedFavorite(tester).customAlias, false);

    await openEditor(tester);
    await tester.enterText(find.byType(TextFormField).first, 'Nickname');
    await tester.tap(find.text(t.general.confirm));
    await tester.pumpAndSettle();
    expect(savedFavorite(tester).alias, 'Nickname');
    expect(savedFavorite(tester).customAlias, true);
  });

  group('clearing the name', () {
    final renamed = _favorite.copyWith(alias: 'Nickname', customAlias: true);

    setUp(() => when(persistence.getFavorites()).thenReturn([renamed]));

    Future<void> clearName(WidgetTester tester) async {
      await openEditor(tester);
      await tester.enterText(find.byType(TextFormField).first, '');
      await tester.tap(find.text(t.general.confirm));
      await tester.pumpAndSettle();
      expect(find.byType(FavoriteEditDialog), findsNothing);
    }

    testWidgets('uses the name of the nearby device', (tester) async {
      await pumpEditor(tester, favorite: renamed);
      await discoverFavorite(tester, 'Nearby device');
      expect(savedFavorite(tester).alias, 'Nickname');

      await clearName(tester);
      expect(savedFavorite(tester), _favorite);
    });

    testWidgets('keeps the last name until the device shows up', (tester) async {
      await pumpEditor(tester, favorite: renamed);

      await clearName(tester);
      expect(savedFavorite(tester).alias, 'Nickname');

      await discoverFavorite(tester, 'Nearby device');
      expect(savedFavorite(tester), _favorite);
    });
  });

  group('adding a favorite', () {
    Future<void> addFavorite(WidgetTester tester, _Http http, {Device? prefilledDevice, String? name}) async {
      when(persistence.getFavorites()).thenReturn([]);
      await tester.pumpWidget(
        RefenaScope(
          overrides: [
            persistenceProvider.overrideWithValue(persistence),
            settingsProvider.overrideWithNotifier((ref) => _TestSettingsService(persistence, _Settings())),
            deviceFullInfoProvider.overrideWithBuilder((ref) => _device('TEST')),
            httpProvider.overrideWithBuilder((ref) => http),
          ],
          child: MaterialApp(
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => FavoriteEditDialog(prefilledDevice: prefilledDevice),
                ),
                child: const Text('Edit favorite'),
              ),
            ),
          ),
        ),
      );
      await openEditor(tester);
      if (name != null) {
        await tester.enterText(find.byType(TextFormField).first, name);
      }
      await tester.enterText(find.byType(TextFormField).at(1), '192.168.1.2');
      await tester.tap(find.text(t.general.confirm));
      await tester.pumpAndSettle();
    }

    testWidgets('a typed address saves the fingerprint of the certificate, not the claimed one', (tester) async {
      final http = _Http(_AnsweringClient(certFingerprint: 'CERT', claimedFingerprint: 'CLAIMED'));

      await addFavorite(tester, http);

      expect(http.pins, isEmpty);
      verify(persistence.setFavorites(argThat(predicate<List<FavoriteDevice>>((devices) => devices.single.fingerprint == 'CERT')))).called(1);
    });

    testWidgets('a picked device is contacted with a client pinned to its fingerprint', (tester) async {
      final http = _Http(_AnsweringClient(certFingerprint: 'KNOWN', claimedFingerprint: 'KNOWN'));

      await addFavorite(tester, http, prefilledDevice: _device('KNOWN'));

      expect(http.pins, ['KNOWN']);
      verify(persistence.setFavorites(argThat(predicate<List<FavoriteDevice>>((devices) => devices.single.fingerprint == 'KNOWN')))).called(1);
    });

    testWidgets('a picked device is not saved when another device answers on its address', (tester) async {
      final http = _Http(_AnsweringClient(certFingerprint: null, claimedFingerprint: 'ATTACKER'));

      await addFavorite(tester, http, prefilledDevice: _device('KNOWN'));

      verifyNever(persistence.setFavorites(any));
      expect(find.byType(FavoriteEditDialog), findsOneWidget);
      expect(find.text(t.general.error), findsOneWidget);
    });

    for (final (description, prefilledDevice, name, alias, customAlias) in [
      ('a typed name is kept as a custom name', null, 'Nickname', 'Nickname', true),
      ('an empty name follows the device', null, '', 'Answering device', false),
      ('an untouched name of a picked device follows the device', _device('KNOWN').copyWith(alias: 'Picked device '), null, 'Picked device', false),
    ]) {
      testWidgets(description, (tester) async {
        final http = _Http(_AnsweringClient(certFingerprint: 'KNOWN', claimedFingerprint: 'KNOWN'));

        await addFavorite(tester, http, prefilledDevice: prefilledDevice, name: name);

        final favorite = savedFavorite(tester);
        expect(favorite.alias, alias);
        expect(favorite.customAlias, customAlias);
      });
    }
  });
}
