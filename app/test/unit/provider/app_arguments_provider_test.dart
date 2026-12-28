import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/pages/home_page_controller.dart';
import 'package:localsend_app/provider/app_arguments_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/selection/selected_sending_files_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';

import '../../mocks.mocks.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockPersistenceService persistence;
  late RefenaContainer container;
  late Directory folder;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    persistence = _PersistenceService();
    container = RefenaContainer(
      overrides: [
        persistenceProvider.overrideWithValue(persistence),
        // There is no page view to switch.
        homePageControllerProvider.overrideWithReducer(reducer: {ChangeTabAction: null}),
      ],
    );
    folder = Directory.systemTemp.createTempSync('localsend destination ');
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    folder.deleteSync(recursive: true);
  });

  test('Should persist the destination without selecting the folder for sending', () async {
    await container.global.dispatchAsync(HandleAppStartArgumentsAction(args: ['--destination=${folder.path}']));

    expect(container.read(settingsProvider).destination, folder.path);
    expect(container.read(selectedSendingFilesProvider), isEmpty);
    verify(persistence.setDestination(folder.path)).called(1);
  });

  test('Should ignore a missing folder', () async {
    await container.global.dispatchAsync(HandleAppStartArgumentsAction(args: ['--destination=${folder.path}/missing']));

    expect(container.read(settingsProvider).destination, null);
    verifyNever(persistence.setDestination(any));
  });

  test('Should not change the destination when only selecting files', () async {
    await container.global.dispatchAsync(SelectFilesFromArgsAction(['--destination=${folder.path}', '--text', 'message']));

    expect(container.read(selectedSendingFilesProvider), hasLength(1));
    verifyNever(persistence.setDestination(any));
  });

  test('Should not change the destination without the flag', () async {
    await container.global.dispatchAsync(HandleAppStartArgumentsAction(args: ['--hidden']));

    verifyNever(persistence.setDestination(any));
  });
}

/// Adds the getter missing in the generated mock.
class _PersistenceService extends MockPersistenceService {
  @override
  bool getAlwaysOnTop() => false;
}
