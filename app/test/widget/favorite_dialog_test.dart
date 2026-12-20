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
import 'package:localsend_app/widget/dialogs/favorite_dialog.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/rust/api/http.dart';
import 'package:localsend_isolates/rust/api/model.dart' as rust;
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';

import '../mocks.mocks.dart';

class _Settings extends Fake implements SettingsState {
  @override
  bool get https => false;
}

class _TestSettingsService extends SettingsService {
  _TestSettingsService(super.persistence, this.testState);

  final SettingsState testState;

  @override
  SettingsState init() => testState;
}

class _UnavailableClient extends Mock implements RsHttpClient {
  bool registerCalled = false;

  @override
  Future<ResultWithPublicKeyRegisterResponseDto> register({
    required rust.ProtocolType protocol,
    required String ip,
    required int port,
    required rust.RegisterDto payload,
  }) async {
    registerCalled = true;
    throw StateError('device unavailable');
  }
}

/// Answers every register request with [certFingerprint] as the presented certificate and [claimedFingerprint] in the body.
class _AnsweringClient extends Mock implements RsHttpClient {
  _AnsweringClient({required this.certFingerprint, required this.claimedFingerprint, this.answerAfter});

  final String? certFingerprint;
  final String claimedFingerprint;

  /// Holds the answer back until this completes.
  final Future<void>? answerAfter;

  @override
  Future<ResultWithPublicKeyRegisterResponseDto> register({
    required rust.ProtocolType protocol,
    required String ip,
    required int port,
    required rust.RegisterDto payload,
  }) async {
    await answerAfter;
    return ResultWithPublicKeyRegisterResponseDto(
      certFingerprint: certFingerprint,
      body: rust.RegisterResponseDto(alias: 'Answering device', version: '2.1', token: claimedFingerprint, hasWebInterface: false),
    );
  }
}

/// Hands out [client] for every pinned fingerprint and records the pins, as the real clients need the native library.
class _Http extends HttpClientCollection {
  _Http(this.client) : super(privateKey: '', certificate: '', discovery: _UnavailableClient());

  final RsHttpClient client;
  final pins = <String>[];

  @override
  RsHttpClient pinnedTo(String fingerprint) {
    pins.add(fingerprint);
    return client;
  }
}

const _thisDevice = Device(
  signalingId: null,
  ip: '192.168.1.100',
  version: '2.0',
  port: 53317,
  alias: 'This device',
  https: false,
  fingerprint: 'TEST',
  deviceModel: null,
  deviceType: DeviceType.desktop,
  download: false,
  channels: [],
);

const _favorite = FavoriteDevice(id: 'id', fingerprint: 'FAVORITE', ip: '192.168.1.2', port: 53317, alias: 'Favorite');

/// Opens the dialog with [_favorite], taps it and returns what the dialog popped with.
Future<Device?> _pickFavorite(WidgetTester tester, _Http http) async {
  final persistence = MockPersistenceService();
  when(persistence.getFavorites()).thenReturn([_favorite]);
  Device? picked;

  await tester.pumpWidget(
    RefenaScope(
      overrides: [
        persistenceProvider.overrideWithValue(persistence),
        settingsProvider.overrideWithNotifier((ref) => _TestSettingsService(persistence, _Settings())),
        deviceFullInfoProvider.overrideWithBuilder((ref) => _thisDevice),
        httpProvider.overrideWithBuilder((ref) => http),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => picked = await showDialog<Device>(context: context, builder: (_) => const FavoritesDialog()),
              child: const Text('Open favorites'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open favorites'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Favorite\n(192.168.1.2)'));
  await tester.pumpAndSettle();
  return picked;
}

void main() {
  testWidgets('a favorite is contacted with a client pinned to its saved fingerprint', (tester) async {
    final http = _Http(_AnsweringClient(certFingerprint: 'FAVORITE', claimedFingerprint: 'FAVORITE'));

    final picked = await _pickFavorite(tester, http);

    expect(http.pins, ['FAVORITE']);
    expect(picked?.fingerprint, 'FAVORITE');
    expect(find.byType(FavoritesDialog), findsNothing);
  });

  testWidgets('the certificate decides who answered, not the fingerprint claimed in the body', (tester) async {
    final http = _Http(_AnsweringClient(certFingerprint: 'ATTACKER', claimedFingerprint: 'FAVORITE'));

    final picked = await _pickFavorite(tester, http);

    expect(picked, isNull);
    expect(find.byType(FavoritesDialog), findsOneWidget);
    expect(find.text(t.general.error), findsOneWidget);
  });

  testWidgets('without encryption a device claiming another fingerprint is not the favorite', (tester) async {
    final http = _Http(_AnsweringClient(certFingerprint: null, claimedFingerprint: 'ATTACKER'));

    final picked = await _pickFavorite(tester, http);

    expect(picked, isNull);
    expect(find.byType(FavoritesDialog), findsOneWidget);
    expect(find.text(t.general.error), findsOneWidget);
  });

  testWidgets('a mismatch arriving after the dialog was closed is ignored', (tester) async {
    final answer = Completer<void>();
    final http = _Http(_AnsweringClient(certFingerprint: null, claimedFingerprint: 'ATTACKER', answerAfter: answer.future));

    await _pickFavorite(tester, http);
    expect(find.byType(FavoritesDialog), findsOneWidget);
    await tester.tap(find.text(t.general.cancel));
    await tester.pumpAndSettle();
    expect(find.byType(FavoritesDialog), findsNothing);
    answer.complete();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  testWidgets('connection error remains scrollable in a short dialog with large text', (tester) async {
    tester.view.physicalSize = const Size(640, 280);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final favorites = List.generate(
      8,
      (index) => FavoriteDevice(
        id: '$index',
        fingerprint: '$index',
        ip: '192.168.1.${index + 1}',
        port: 53317,
        alias: 'Device $index',
      ),
    );
    final persistence = MockPersistenceService();
    when(persistence.getFavorites()).thenReturn(favorites);
    final settings = _Settings();
    final client = _UnavailableClient();

    await tester.pumpWidget(
      RefenaScope(
        overrides: [
          persistenceProvider.overrideWithValue(persistence),
          settingsProvider.overrideWithNotifier((ref) => _TestSettingsService(persistence, settings)),
          deviceFullInfoProvider.overrideWithBuilder(
            (ref) => _thisDevice,
          ),
          httpProvider.overrideWithBuilder((ref) => _Http(client)),
        ],
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2.5)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<void>(context: context, builder: (_) => const FavoritesDialog()),
                child: const Text('Open favorites'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open favorites'));
    await tester.pumpAndSettle();

    expect(find.text('Device 0\n(192.168.1.1)'), findsOneWidget);
    expect(tester.takeException(), isNull);
    final favoriteText = find.text('Device 0\n(192.168.1.1)');
    final visiblePart = tester.getRect(favoriteText).intersect(tester.getRect(find.byType(SingleChildScrollView).first));
    expect(visiblePart.height, greaterThan(20));
    await tester.tapAt(visiblePart.center);
    await tester.pumpAndSettle();

    expect(client.registerCalled, isTrue);
    expect(find.text(t.general.error), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.ensureVisible(find.byIcon(Icons.info));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.info).hitTestable(), findsOneWidget);
    await tester.tap(find.byIcon(Icons.info));
    await tester.pumpAndSettle();
    expect(find.textContaining('device unavailable'), findsOneWidget);
  });
}
