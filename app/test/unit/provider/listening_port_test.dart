import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/util/listening_port.dart';
import 'package:localsend_isolates/constants.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('only accepts usable decimal ports in settings', () {
    for (final value in ['', '0', '000', '-1', '65536', '0x10', '1.5']) {
      expect(parseListeningPort(value), isNull, reason: value);
    }
    for (final port in [1, 55444, 65535]) {
      expect(parseListeningPort(port.toString()), port);
    }
  });

  for (final port in [-1, 0, 1, 55444, 65535, 65536]) {
    test('restores a usable listening port when preferences contain $port', () async {
      SharedPreferences.setMockInitialValues({'ls_port': port, 'ls_security_context': '{}', 'ls_alias': 'Receiver'});
      final settings = await PersistenceService.initialize(supportsDynamicColors: false);
      expect(settings.getPort(), port >= 1 && port <= 65535 ? port : defaultPort);
    });
  }
}
