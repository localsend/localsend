import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/state/network_state.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/provider/local_ip_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/widget/dialogs/address_input_dialog.dart';
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';

import '../mocks.mocks.dart';

class _TestSettings extends Fake implements SettingsState {
  @override
  bool get https => true;

  @override
  int get port => 53317;
}

class _TestSettingsService extends SettingsService {
  _TestSettingsService(super.persistence);

  @override
  SettingsState init() => _TestSettings();
}

class _TestLocalIpService extends LocalIpService {
  _TestLocalIpService(super.settingsService);

  @override
  NetworkState init() => const NetworkState(localIps: ['192.168.1.10'], initialized: true);

  @override
  get initialAction => null;
}

void main() {
  testWidgets('mode selector scrolls horizontally on narrow width without overflowing and selects IP mode', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(220, 1200);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final persistence = MockPersistenceService();
    when(persistence.isHttps()).thenReturn(true);
    when(persistence.getPort()).thenReturn(53317);

    await tester.pumpWidget(
      RefenaScope(
        overrides: [
          persistenceProvider.overrideWithValue(persistence),
          settingsProvider.overrideWithNotifier((ref) => _TestSettingsService(persistence)),
          localIpProvider.overrideWithNotifier((ref) => _TestLocalIpService(ref.notifier(settingsProvider))),
        ],
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: const Scaffold(
            body: AddressInputDialog(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(Scrollbar), findsOneWidget);

    final ipModeLabel = find.text(t.dialogs.addressInput.ip);
    final scrollable = find.byType(SingleChildScrollView);
    expect(scrollable, findsOneWidget);

    await tester.ensureVisible(ipModeLabel);
    await tester.pumpAndSettle();
    await tester.tap(ipModeLabel);
    await tester.pumpAndSettle();

    final textField = tester.widget<TextField>(find.descendant(of: find.byType(TextFormField), matching: find.byType(TextField)));
    expect(textField.decoration?.prefixText, 'IP: ');
    expect(tester.takeException(), isNull);
  });
}
