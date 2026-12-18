import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/state/network_state.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/provider/local_ip_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/widget/dialogs/address_input_dialog.dart';
import 'package:refena_flutter/refena_flutter.dart';

import '../mocks.mocks.dart';

class _Settings extends Fake implements SettingsState {
  @override
  int get port => 53317;
}

class _TestSettingsService extends SettingsService {
  _TestSettingsService(super.persistence);

  @override
  SettingsState init() => _Settings();
}

class _TestLocalIpService extends LocalIpService {
  _TestLocalIpService(super.settingsService);

  @override
  NetworkState init() => const NetworkState(localIps: ['192.168.1.100'], initialized: true);

  @override
  get initialAction => null;
}

void main() {
  tearDown(() => LocaleSettings.setLocaleSync(AppLocale.en));

  testWidgets('input mode buttons fit on a narrow phone with long labels', (tester) async {
    await tester.runAsync(() => LocaleSettings.setLocale(AppLocale.ptBr));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 740);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final persistence = MockPersistenceService();
    final settings = _TestSettingsService(persistence);
    await tester.pumpWidget(
      RefenaScope(
        overrides: [
          settingsProvider.overrideWithNotifier((ref) => settings),
          localIpProvider.overrideWithNotifier((ref) => _TestLocalIpService(settings)),
        ],
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)),
            child: child!,
          ),
          home: const Scaffold(),
        ),
      ),
    );
    // ignore: unawaited_futures
    showDialog<void>(context: tester.element(find.byType(Scaffold)), builder: (_) => const AddressInputDialog());
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final ipButton = find.text(t.dialogs.addressInput.ip).first;
    await tester.ensureVisible(ipButton);
    await tester.pumpAndSettle();
    await tester.tap(ipButton);
    await tester.pumpAndSettle();
    expect(find.text('IP: '), findsOneWidget);
  });
}
