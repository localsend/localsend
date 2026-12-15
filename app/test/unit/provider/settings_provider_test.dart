import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    SharedPreferences.setMockInitialValues({
      'ls_version': 4,
      'ls_security_context': '{}',
    });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
  });

  test('autoCopyImage defaults to false and persists when updated', () async {
    final persistence = await PersistenceService.initialize(supportsDynamicColors: false);
    expect(persistence.isAutoCopyImage(), isFalse);

    final container = RefenaContainer(
      overrides: [
        persistenceProvider.overrideWithValue(persistence),
      ],
    );
    addTearDown(container.disposeContainer);

    expect(container.read(settingsProvider).autoCopyImage, isFalse);

    await container.notifier(settingsProvider).setAutoCopyImage(true);

    expect(container.read(settingsProvider).autoCopyImage, isTrue);
    expect(persistence.isAutoCopyImage(), isTrue);

    await container.notifier(settingsProvider).setAutoCopyImage(false);

    expect(container.read(settingsProvider).autoCopyImage, isFalse);
    expect(persistence.isAutoCopyImage(), isFalse);
  });
}
