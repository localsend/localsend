import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/persistence/favorite_device.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/http_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/widget/dialogs/favorite_edit_dialog.dart';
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

/// Answers every register request with [certFingerprint] as the presented certificate and [claimedFingerprint] in the body.
class _AnsweringClient extends Mock implements RsHttpClient {
  _AnsweringClient({required this.certFingerprint, required this.claimedFingerprint, this.delay, this.alias = 'Answering device'});

  final Future<void>? delay;
  final String alias;

  final String? certFingerprint;
  final String claimedFingerprint;

  @override
  Future<ResultWithPublicKeyRegisterResponseDto> register({
    required rust.ProtocolType protocol,
    required String ip,
    required int port,
    required rust.RegisterDto payload,
  }) async {
    await delay;
    return ResultWithPublicKeyRegisterResponseDto(
      certFingerprint: certFingerprint,
      body: rust.RegisterResponseDto(alias: alias, version: '2.1', token: claimedFingerprint, hasWebInterface: false),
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

Device _device(String fingerprint, {String alias = 'Nearby device'}) {
  return Device(
    signalingId: null,
    ip: '192.168.1.2',
    version: '2.1',
    port: 53317,
    alias: alias,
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

  Future<void> pumpEditor(WidgetTester tester, {FavoriteDevice favorite = _favorite, _Http? http}) async {
    when(persistence.getFavorites()).thenReturn([favorite]);
    await tester.pumpWidget(
      RefenaScope(
        overrides: [
          persistenceProvider.overrideWithValue(persistence),
          settingsProvider.overrideWithNotifier((ref) => _TestSettingsService(persistence, _Settings())),
          deviceFullInfoProvider.overrideWithBuilder((ref) => _device('TEST')),
          if (http != null) httpProvider.overrideWithBuilder((ref) => http),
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
    final http = _Http(_AnsweringClient(certFingerprint: _favorite.fingerprint, claimedFingerprint: _favorite.fingerprint, alias: _favorite.alias));
    await pumpEditor(tester, http: http);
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
    expect(http.pins, [_favorite.fingerprint, _favorite.fingerprint]);
  });

  testWidgets('saving a favorite closes the editor', (tester) async {
    await pumpEditor(tester);
    await openEditor(tester);

    await tester.enterText(find.byType(TextFormField).first, 'Changed');
    await tester.tap(find.text(t.general.confirm));
    await tester.pumpAndSettle();

    verify(
      persistence.setFavorites(
        argThat(predicate<List<FavoriteDevice>>((devices) => devices.single.alias == 'Changed' && devices.single.customAlias)),
      ),
    ).called(1);
    expect(find.byType(FavoriteEditDialog), findsNothing);
    expect(find.text('Edit favorite'), findsOneWidget);
  });

  testWidgets('an offline save error leaves the nickname available for retry', (tester) async {
    when(persistence.setFavorites(any)).thenAnswer((_) async => throw StateError('Save failed'));
    await pumpEditor(tester);
    await openEditor(tester);
    await tester.enterText(find.byType(TextFormField).first, 'Desk');
    await tester.tap(find.text(t.general.confirm));
    await tester.pumpAndSettle();

    expect(find.text(t.general.error), findsOneWidget);
    expect(find.text('Desk'), findsOneWidget);
    when(persistence.setFavorites(any)).thenAnswer((_) async {});
    await tester.tap(find.text(t.general.confirm));
    await tester.pumpAndSettle();
    expect(find.byType(FavoriteEditDialog), findsNothing);
  });

  testWidgets('clearing an automatic name fetches the current name and disables Delete until the reply', (tester) async {
    final reply = Completer<void>();
    final http = _Http(_AnsweringClient(certFingerprint: _favorite.fingerprint, claimedFingerprint: _favorite.fingerprint, delay: reply.future));
    await pumpEditor(tester, http: http);
    await openEditor(tester);
    await tester.enterText(find.byType(TextFormField).first, '');
    await tester.tap(find.text(t.general.confirm));
    await tester.pump();

    expect(http.pins, [_favorite.fingerprint]);
    expect(tester.widget<TextButton>(find.ancestor(of: find.byIcon(Icons.delete), matching: find.bySubtype<TextButton>())).enabled, isFalse);
    verifyNever(persistence.setFavorites(any));

    reply.complete();
    await tester.pumpAndSettle();
    verify(persistence.setFavorites([_favorite.copyWith(alias: 'Answering device')])).called(1);
    expect(find.byType(FavoriteEditDialog), findsNothing);
  });

  testWidgets('clearing a nickname restores the name advertised by the saved device', (tester) async {
    final http = _Http(_AnsweringClient(certFingerprint: _favorite.fingerprint, claimedFingerprint: _favorite.fingerprint));
    await pumpEditor(
      tester,
      favorite: _favorite.copyWith(alias: 'Desk', customAlias: true),
      http: http,
    );
    await openEditor(tester);
    await tester.enterText(find.byType(TextFormField).first, '');
    await tester.tap(find.text(t.general.confirm));
    await tester.pumpAndSettle();

    expect(http.pins, [_favorite.fingerprint]);
    verify(persistence.setFavorites([_favorite.copyWith(alias: 'Answering device')])).called(1);
    expect(find.byType(FavoriteEditDialog), findsNothing);
  });

  testWidgets('clearing a nickname does not accept a different device at the saved address', (tester) async {
    final http = _Http(_AnsweringClient(certFingerprint: null, claimedFingerprint: 'OTHER'));
    await pumpEditor(
      tester,
      favorite: _favorite.copyWith(alias: 'Desk', customAlias: true),
      http: http,
    );
    await openEditor(tester);
    await tester.enterText(find.byType(TextFormField).first, '');
    await tester.tap(find.text(t.general.confirm));
    await tester.pumpAndSettle();

    verifyNever(persistence.setFavorites(any));
    expect(find.text(t.general.error), findsOneWidget);
  });

  testWidgets('a blank automatic name cannot save an address belonging to another device', (tester) async {
    final http = _Http(_AnsweringClient(certFingerprint: null, claimedFingerprint: 'OTHER'));
    await pumpEditor(tester, http: http);
    await openEditor(tester);
    await tester.enterText(find.byType(TextFormField).first, '');
    await tester.enterText(find.byType(TextFormField).at(1), '192.168.1.3');
    await tester.tap(find.text(t.general.confirm));
    await tester.pumpAndSettle();

    expect(http.pins, [_favorite.fingerprint]);
    verifyNever(persistence.setFavorites(any));
    expect(find.text(t.general.error), findsOneWidget);
  });

  testWidgets('changing the address keeps a custom nickname', (tester) async {
    final http = _Http(_AnsweringClient(certFingerprint: _favorite.fingerprint, claimedFingerprint: _favorite.fingerprint));
    final favorite = _favorite.copyWith(alias: 'Desk', customAlias: true);
    await pumpEditor(tester, favorite: favorite, http: http);
    await openEditor(tester);
    await tester.enterText(find.byType(TextFormField).at(1), '192.168.1.3');
    await tester.tap(find.text(t.general.confirm));
    await tester.pumpAndSettle();

    expect(http.pins, [_favorite.fingerprint]);
    verify(persistence.setFavorites([favorite.copyWith(ip: '192.168.1.3')])).called(1);
  });

  testWidgets('a late reply after Cancel cannot clear the nickname', (tester) async {
    final reply = Completer<void>();
    final http = _Http(_AnsweringClient(certFingerprint: _favorite.fingerprint, claimedFingerprint: _favorite.fingerprint, delay: reply.future));
    await pumpEditor(
      tester,
      favorite: _favorite.copyWith(alias: 'Desk', customAlias: true),
      http: http,
    );
    await openEditor(tester);
    await tester.enterText(find.byType(TextFormField).first, '');
    await tester.tap(find.text(t.general.confirm));
    await tester.pump();
    expect(http.pins, [_favorite.fingerprint]);
    await tester.tap(find.text(t.general.cancel));
    reply.complete();
    await tester.pumpAndSettle();

    verifyNever(persistence.setFavorites(any));
    expect(find.byType(FavoriteEditDialog), findsNothing);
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

    testWidgets('a typed nickname is saved as a custom alias', (tester) async {
      final http = _Http(_AnsweringClient(certFingerprint: 'CERT', claimedFingerprint: 'CERT'));
      await addFavorite(tester, http, name: 'Desk');
      final saved = (verify(persistence.setFavorites(captureAny)).captured.single as List<FavoriteDevice>).single;
      expect(saved.alias, 'Desk');
      expect(saved.customAlias, isTrue);
    });

    testWidgets('a typed address saves the fingerprint of the certificate, not the claimed one', (tester) async {
      final http = _Http(_AnsweringClient(certFingerprint: 'CERT', claimedFingerprint: 'CLAIMED'));

      await addFavorite(tester, http);

      expect(http.pins, isEmpty);
      verify(persistence.setFavorites(argThat(predicate<List<FavoriteDevice>>((devices) => devices.single.fingerprint == 'CERT')))).called(1);
    });

    testWidgets('a prefilled name with trailing spaces remains automatic', (tester) async {
      final http = _Http(_AnsweringClient(certFingerprint: 'KNOWN', claimedFingerprint: 'KNOWN', alias: 'Desk '));
      await addFavorite(tester, http, prefilledDevice: _device('KNOWN', alias: 'Desk '));
      final saved = (verify(persistence.setFavorites(captureAny)).captured.single as List<FavoriteDevice>).single;
      expect(saved.customAlias, isFalse);
      expect(saved.alias, 'Desk ');
    });

    testWidgets('a picked device is contacted with a client pinned to its fingerprint', (tester) async {
      final http = _Http(_AnsweringClient(certFingerprint: 'KNOWN', claimedFingerprint: 'KNOWN'));

      await addFavorite(tester, http, prefilledDevice: _device('KNOWN'));

      expect(http.pins, ['KNOWN']);
      verify(
        persistence.setFavorites(
          argThat(predicate<List<FavoriteDevice>>((devices) => devices.single.fingerprint == 'KNOWN' && !devices.single.customAlias)),
        ),
      ).called(1);
    });

    testWidgets('a picked device is not saved when another device answers on its address', (tester) async {
      final http = _Http(_AnsweringClient(certFingerprint: null, claimedFingerprint: 'ATTACKER'));

      await addFavorite(tester, http, prefilledDevice: _device('KNOWN'));

      verifyNever(persistence.setFavorites(any));
      expect(find.byType(FavoriteEditDialog), findsOneWidget);
      expect(find.text(t.general.error), findsOneWidget);
    });
  });
}
