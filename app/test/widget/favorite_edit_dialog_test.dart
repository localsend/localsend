import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

  testWidgets('a typed name becomes a custom name', (tester) async {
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

    testWidgets('explains that the name stays while the device is not nearby', (tester) async {
      await pumpEditor(tester, favorite: renamed);
      final explanation = find.text(t.dialogs.favoriteEditDialog.nameUnavailable);

      await openEditor(tester);
      expect(explanation, findsNothing);

      await tester.enterText(find.byType(TextFormField).first, '');
      await tester.pumpAndSettle();
      expect(explanation, findsOneWidget);

      await tester.enterText(find.byType(TextFormField).first, 'N');
      await tester.pumpAndSettle();
      expect(explanation, findsNothing);

      await tester.enterText(find.byType(TextFormField).first, '');
      await tester.pumpAndSettle();
      expect(explanation, findsOneWidget);

      await discoverFavorite(tester, 'Nearby device');
      await tester.pumpAndSettle();
      expect(explanation, findsNothing);
    });

    testWidgets('the same name typed again before the device shows up is kept', (tester) async {
      await pumpEditor(tester, favorite: renamed);
      await clearName(tester);

      // Reopen the editor with the saved favorite, which follows the device now.
      await pumpEditor(tester, favorite: savedFavorite(tester));
      await openEditor(tester);
      await tester.enterText(find.byType(TextFormField).first, 'Nickname');
      await tester.tap(find.text(t.general.confirm));
      await tester.pumpAndSettle();

      await discoverFavorite(tester, 'Nearby device');
      expect(savedFavorite(tester), renamed);
    });
  });

  testWidgets('an automatic name is only shown as a hint', (tester) async {
    await pumpEditor(tester);
    await openEditor(tester);
    final auto = t.dialogs.favoriteEditDialog.auto;
    final nameField = find.byType(TextFormField).first;

    expect(tester.widget<TextFormField>(nameField).controller!.text, '');
    expect(find.text('Nearby device $auto'), findsOneWidget);

    await tester.enterText(nameField, 'Nickname');
    await tester.enterText(nameField, '');
    await tester.pumpAndSettle();
    expect(find.text(t.dialogs.favoriteEditDialog.nameUnavailable), findsNothing);

    await discoverFavorite(tester, 'Renamed device');
    await tester.pumpAndSettle();
    expect(find.text('Renamed device $auto'), findsOneWidget);
  });

  Future<void> enterNames(WidgetTester tester, List<String> names) async {
    for (final name in names) {
      await tester.enterText(find.byType(TextFormField).first, name);
      // The undo history only records changes after a pause.
      await tester.pump(const Duration(seconds: 1));
    }
  }

  Future<void> undo(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  final custom = _favorite.copyWith(alias: 'Nickname', customAlias: true);

  for (final nearby in [false, true]) {
    group(nearby ? 'with the device nearby' : 'with the device not nearby', () {
      // The custom name after saving, or null if the favorite follows the device.
      for (final (description, favorite, edit, customName) in <(String, FavoriteDevice, Future<void> Function(WidgetTester), String?)>[
        ('an untouched automatic name follows the device', _favorite, (_) async {}, null),
        ('an untouched custom name is kept', custom, (_) async {}, 'Nickname'),
        ('a cleared custom name follows the device', custom, (tester) => enterNames(tester, ['']), null),
        ('an automatic name typed again is kept', _favorite, (tester) => enterNames(tester, ['', 'Nearby device']), 'Nearby device'),
        ('a custom name typed again is kept', custom, (tester) => enterNames(tester, ['', 'Nickname']), 'Nickname'),
        ('a typed and removed name follows the device', _favorite, (tester) => enterNames(tester, ['N', 'Nickname', ' ']), null),
        ('an untouched automatic one-letter name follows the device', _favorite.copyWith(alias: 'X'), (_) async {}, null),
        ('an automatic one-letter name typed again is kept', _favorite.copyWith(alias: 'X'), (tester) => enterNames(tester, ['X']), 'X'),
        ('a typed one-letter name is kept', _favorite, (tester) => enterNames(tester, ['X']), 'X'),
        ('an untouched custom one-letter name is kept', custom.copyWith(alias: 'X'), (_) async {}, 'X'),
        (
          'clearing an automatic name and undoing it follows the device',
          _favorite,
          (tester) async {
            await enterNames(tester, ['']);
            await undo(tester);
          },
          null,
        ),
        (
          'typing a name and undoing it follows the device',
          _favorite,
          (tester) async {
            await enterNames(tester, ['Nickname']);
            await undo(tester);
            expect(find.text('Nickname'), findsNothing);
          },
          null,
        ),
        (
          'clearing a custom name and undoing it keeps the name',
          custom,
          (tester) async {
            await enterNames(tester, ['']);
            await undo(tester);
            expect(find.text('Nickname'), findsOneWidget);
            expect(find.text(t.dialogs.favoriteEditDialog.nameUnavailable), findsNothing);
          },
          'Nickname',
        ),
      ]) {
        testWidgets(description, (tester) async {
          when(persistence.getFavorites()).thenReturn([favorite]);
          final deviceName = favorite.customAlias ? 'Nearby device' : favorite.alias;
          await pumpEditor(tester, favorite: favorite);
          if (nearby) {
            await discoverFavorite(tester, deviceName);
          }

          await openEditor(tester);
          await tester.showKeyboard(find.byType(TextFormField).first);
          await tester.pump(const Duration(seconds: 1));
          await edit(tester);
          await tester.tap(find.text(t.general.confirm));
          await tester.pumpAndSettle();

          expect(savedFavorite(tester).customAlias, customName != null);
          expect(savedFavorite(tester).alias, customName ?? (nearby ? deviceName : favorite.alias));

          await discoverFavorite(tester, 'Renamed device');
          expect(savedFavorite(tester).alias, customName ?? 'Renamed device');
        }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
      }
    });
  }

  group('adding a favorite', () {
    Future<void> openAddDialog(WidgetTester tester, _Http http, {Device? prefilledDevice}) async {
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
    }

    Future<void> addFavorite(WidgetTester tester, _Http http, {Device? prefilledDevice, String? name}) async {
      await openAddDialog(tester, http, prefilledDevice: prefilledDevice);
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

    testWidgets('the name of a picked device is only shown as a hint', (tester) async {
      final http = _Http(_AnsweringClient(certFingerprint: 'KNOWN', claimedFingerprint: 'KNOWN'));

      await openAddDialog(tester, http, prefilledDevice: _device('KNOWN'));

      expect(tester.widget<TextFormField>(find.byType(TextFormField).first).controller!.text, '');
      expect(find.text('Nearby device ${t.dialogs.favoriteEditDialog.auto}'), findsOneWidget);
    });

    for (final (description, prefilledDevice, name, alias, customAlias) in [
      ('a typed name is kept as a custom name', null, 'Nickname', 'Nickname', true),
      ('an empty name follows the device', null, '', 'Answering device', false),
      (
        'an untouched name of a picked device follows the device',
        _device('KNOWN').copyWith(alias: 'Picked device '),
        null,
        'Answering device',
        false,
      ),
      ('the exact name of a picked device typed again is kept', _device('KNOWN'), 'Nearby device', 'Nearby device', true),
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
