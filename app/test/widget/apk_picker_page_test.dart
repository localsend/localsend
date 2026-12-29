import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:device_apps/device_apps.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/pages/apk_picker_page.dart';
import 'package:localsend_app/provider/apk_provider.dart';
import 'package:localsend_app/provider/selection/selected_sending_files_provider.dart';
import 'package:localsend_app/util/native/cross_file_converters.dart';
import 'package:localsend_app/widget/file_thumbnail.dart';
import 'package:refena_flutter/refena_flutter.dart';

const _channel = MethodChannel('g123k/device_apps');

// 1x1 transparent PNG.
const _testIconBase64 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
final _testIconBytes = base64.decode(_testIconBase64);

Map<String, Object?> _appMap({
  required String name,
  required String packageName,
  String? apkPath,
  String? iconBase64,
}) {
  return {
    'app_name': name,
    'apk_file_path': apkPath ?? '/data/app/$packageName/base.apk',
    'package_name': packageName,
    'version_code': 1,
    'version_name': '1.0.0',
    'data_dir': '/data/user/0/$packageName',
    'system_app': false,
    'install_time': 1000,
    'update_time': 1000,
    'is_enabled': true,
    'category': 7,
    'app_icon': ?iconBase64,
  };
}

class _FakeApkFile implements File {
  @override
  final String path;

  final int _length;

  _FakeApkFile(this.path, {int length = 2048}) : _length = length;

  @override
  Future<int> length() async => _length;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, null);
  });

  Future<RefenaContainer> pumpPicker(
    WidgetTester tester, {
    bool pushOnNavigator = false,
  }) async {
    final container = RefenaContainer(
      overrides: [
        apkSizeProvider.overrideWithFutureBuilder((_, _) async => 2048),
      ],
    );

    final theme = ThemeData(
      inputDecorationTheme: const InputDecorationTheme(fillColor: Colors.grey),
    );

    if (pushOnNavigator) {
      await tester.pumpWidget(
        RefenaScope.withContainer(
          key: ValueKey(container),
          container: container,
          child: MaterialApp(
            theme: theme,
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () {
                    unawaited(
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(builder: (_) => const ApkPickerPage()),
                      ),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    } else {
      await tester.pumpWidget(
        RefenaScope.withContainer(
          key: ValueKey(container),
          container: container,
          child: MaterialApp(
            theme: theme,
            home: const ApkPickerPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    return container;
  }

  testWidgets('scans apps without icons and only fetches icons for visible tiles', (tester) async {
    final apps = List.generate(
      600,
      (i) => _appMap(
        name: 'App ${i.toString().padLeft(3, '0')}',
        packageName: 'com.example.app$i',
      ),
    );
    bool? includeIconsArg;
    final iconCalls = <String>[];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (call) async {
      switch (call.method) {
        case 'getInstalledApps':
          final args = call.arguments as Map<dynamic, dynamic>;
          includeIconsArg = args['include_app_icons'] as bool?;
          return apps;
        case 'getApp':
          final args = call.arguments as Map<dynamic, dynamic>;
          final packageName = args['package_name'] as String;
          expect(args['include_app_icon'], isTrue);
          iconCalls.add(packageName);
          return _appMap(
            name: packageName,
            packageName: packageName,
            iconBase64: _testIconBase64,
          );
        default:
          return null;
      }
    });

    await pumpPicker(tester);

    expect(includeIconsArg, isFalse);
    expect(find.text(t.apkPickerPage.apps(n: 600)), findsOneWidget);
    expect(iconCalls, isNotEmpty);
    expect(iconCalls.length, lessThan(30));
    expect(tester.takeException(), isNull);
  });

  testWidgets('handles missing and failing app icons without crashing', (tester) async {
    final apps = [
      _appMap(name: 'Alpha Valid', packageName: 'com.example.valid'),
      _appMap(name: 'Beta Missing', packageName: 'com.example.missing'),
      _appMap(name: 'Gamma Error', packageName: 'com.example.error'),
    ];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (call) async {
      switch (call.method) {
        case 'getInstalledApps':
          return apps;
        case 'getApp':
          final args = call.arguments as Map<dynamic, dynamic>;
          final packageName = args['package_name'] as String;
          if (packageName == 'com.example.valid') {
            return _appMap(name: 'Alpha Valid', packageName: packageName, iconBase64: _testIconBase64);
          }
          if (packageName == 'com.example.missing') {
            return _appMap(name: 'Beta Missing', packageName: packageName);
          }
          throw PlatformException(code: 'ERROR', message: 'icon unavailable');
        default:
          return null;
      }
    });

    await pumpPicker(tester);

    final thumbnails = tester.widgetList<MemoryThumbnail>(find.byType(MemoryThumbnail)).toList();
    expect(thumbnails, hasLength(3));
    expect(thumbnails[0].bytes, _testIconBytes);
    expect(thumbnails[1].bytes, isNull);
    expect(thumbnails[2].bytes, isNull);
    expect(find.byType(Image), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('picking single and multiple apps preserves cached thumbnails', (tester) async {
    final apps = [
      _appMap(name: 'Alpha Valid', packageName: 'com.example.valid'),
      _appMap(name: 'Beta Error', packageName: 'com.example.error'),
    ];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (call) async {
      switch (call.method) {
        case 'getInstalledApps':
          return apps;
        case 'getApp':
          final args = call.arguments as Map<dynamic, dynamic>;
          final packageName = args['package_name'] as String;
          if (packageName == 'com.example.valid') {
            return _appMap(name: 'Alpha Valid', packageName: packageName, iconBase64: _testIconBase64);
          }
          throw PlatformException(code: 'ERROR', message: 'icon unavailable');
        default:
          return null;
      }
    });

    await IOOverrides.runZoned(
      () async {
        final singleValidContainer = await pumpPicker(tester, pushOnNavigator: true);
        await tester.tap(find.text('Alpha Valid'));
        await tester.pumpAndSettle();
        final validFiles = singleValidContainer.read(selectedSendingFilesProvider);
        expect(find.byType(ApkPickerPage), findsNothing);
        expect(validFiles, hasLength(1));
        expect(validFiles.first.name, 'Alpha Valid - v1.0.0.apk');
        expect(validFiles.first.thumbnail, _testIconBytes);

        final singleErrorContainer = await pumpPicker(tester, pushOnNavigator: true);
        await tester.tap(find.text('Beta Error'));
        await tester.pumpAndSettle();
        final errorFiles = singleErrorContainer.read(selectedSendingFilesProvider);
        expect(find.byType(ApkPickerPage), findsNothing);
        expect(errorFiles, hasLength(1));
        expect(errorFiles.first.name, 'Beta Error - v1.0.0.apk');
        expect(errorFiles.first.thumbnail, isNull);

        final multiContainer = await pumpPicker(tester, pushOnNavigator: true);
        await tester.tap(find.byType(Switch));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Alpha Valid'));
        await tester.tap(find.text('Beta Error'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Add 2 Apps'));
        await tester.pumpAndSettle();
        final multiFiles = multiContainer.read(selectedSendingFilesProvider);
        expect(find.byType(ApkPickerPage), findsNothing);
        expect(multiFiles, hasLength(2));
        expect(multiFiles[0].name, 'Alpha Valid - v1.0.0.apk');
        expect(multiFiles[0].thumbnail, _testIconBytes);
        expect(multiFiles[1].name, 'Beta Error - v1.0.0.apk');
        expect(multiFiles[1].thumbnail, isNull);
      },
      createFile: (path) => _FakeApkFile(path),
    );
  });

  testWidgets('selecting an app does not wait for a pending icon lookup', (tester) async {
    final pendingIcon = Completer<Map<String, Object?>?>();
    final apps = [_appMap(name: 'Pending App', packageName: 'com.example.pending')];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (call) {
      return switch (call.method) {
        'getInstalledApps' => Future.value(apps),
        'getApp' => pendingIcon.future,
        _ => Future.value(null),
      };
    });

    await IOOverrides.runZoned(
      () async {
        final container = await pumpPicker(tester, pushOnNavigator: true);
        await tester.tap(find.text('Pending App'));
        await tester.pumpAndSettle();

        expect(find.byType(ApkPickerPage), findsNothing);
        final files = container.read(selectedSendingFilesProvider);
        expect(files, hasLength(1));
        expect(files.first.name, 'Pending App - v1.0.0.apk');
        expect(files.first.thumbnail, isNull);
        expect(pendingIcon.isCompleted, isFalse);
      },
      createFile: (path) => _FakeApkFile(path),
    );

    pendingIcon.complete(null);
  });

  test('convertApplication uses explicit thumbnail and falls back to ApplicationWithIcon', () async {
    final tempDir = Directory.systemTemp.createTempSync('localsend_apk_test_');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final apkFile = File('${tempDir.path}/sample.apk')..writeAsBytesSync([1, 2, 3, 4]);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'getApp') {
        final args = call.arguments as Map<dynamic, dynamic>;
        final includeIcon = args['include_app_icon'] as bool;
        return _appMap(
          name: 'Sample',
          packageName: 'com.example.sample',
          apkPath: apkFile.path,
          iconBase64: includeIcon ? _testIconBase64 : null,
        );
      }
      return null;
    });

    final plainApp = (await DeviceApps.getApp('com.example.sample', false))!;
    final iconApp = (await DeviceApps.getApp('com.example.sample', true))!;
    expect(plainApp, isNot(isA<ApplicationWithIcon>()));
    expect(iconApp, isA<ApplicationWithIcon>());

    final withExplicitThumbnail = await CrossFileConverters.convertApplication(plainApp, thumbnail: _testIconBytes);
    expect(withExplicitThumbnail.thumbnail, _testIconBytes);
    expect(withExplicitThumbnail.size, 4);

    final withFallbackIcon = await CrossFileConverters.convertApplication(iconApp);
    expect(withFallbackIcon.thumbnail, _testIconBytes);
    expect(withFallbackIcon.size, 4);

    final withoutIcon = await CrossFileConverters.convertApplication(plainApp);
    expect(withoutIcon.thumbnail, isNull);
  });
}
