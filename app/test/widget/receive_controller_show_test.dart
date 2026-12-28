import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/pages/home_page.dart';
import 'package:localsend_app/pages/home_page_controller.dart';
import 'package:localsend_app/provider/network/server/controller/receive_controller.dart';
import 'package:localsend_app/provider/network/server/server_utils.dart';
import 'package:localsend_app/provider/selection/selected_sending_files_provider.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/rust/api/model.dart' show FileMetadata;
import 'package:localsend_isolates/rust/frb_generated.dart';
import 'package:path/path.dart' as p;
import 'package:refena_flutter/addons.dart';
import 'package:refena_flutter/refena_flutter.dart';

class _MockRustLibApi extends Fake implements RustLibApi {
  @override
  Future<FileMetadata?> crateApiMetadataReadFileMetadata({required String path}) async => null;
}

class _FailingDirectory extends Fake implements Directory {
  @override
  bool existsSync() => true;

  @override
  Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) {
    return Stream<FileSystemEntity>.error(const FileSystemException('Directory unavailable'));
  }
}

void main() {
  setUpAll(() {
    RustLib.initMock(api: _MockRustLibApi());
  });

  group('shouldShowExistingWindowOnHandover', () {
    test('shows window for manual launches without --hidden', () {
      expect(shouldShowExistingWindowOnHandover(const [], hasActivationPayload: false), isTrue);
      expect(shouldShowExistingWindowOnHandover(const ['-v'], hasActivationPayload: false), isTrue);
      expect(shouldShowExistingWindowOnHandover(const [r'C:\file.txt'], hasActivationPayload: false), isTrue);
      expect(shouldShowExistingWindowOnHandover(const [r'C:\file.txt'], hasActivationPayload: true), isTrue);
    });

    test('keeps window hidden for --hidden launches without an activation payload', () {
      expect(shouldShowExistingWindowOnHandover(const ['--hidden'], hasActivationPayload: false), isFalse);
      expect(shouldShowExistingWindowOnHandover(const ['--hidden', '-v'], hasActivationPayload: false), isFalse);
      expect(shouldShowExistingWindowOnHandover(const ['--hidden', 'missing.txt'], hasActivationPayload: false), isFalse);
    });

    test('shows window for --hidden launches when an activation payload was loaded', () {
      expect(shouldShowExistingWindowOnHandover(const ['--hidden', 'existing.txt'], hasActivationPayload: true), isTrue);
      expect(shouldShowExistingWindowOnHandover(const ['--hidden', '--text', 'hello'], hasActivationPayload: true), isTrue);
    });
  });

  group('ReceiveController.onShow', () {
    late RefenaContainer ref;
    late int showCount;
    late bool shouldShowThrow;
    late ReceiveController controller;
    late Directory tempDir;

    final windowsVariant = TargetPlatformVariant.only(TargetPlatform.windows);
    final androidVariant = TargetPlatformVariant.only(TargetPlatform.android);

    Future<void> mount(WidgetTester tester) async {
      showCount = 0;
      shouldShowThrow = false;
      ref = RefenaContainer();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: ref.read(navigationProvider).key,
          home: PageView(
            controller: ref.read(homePageControllerProvider).controller,
            children: const [Text('Receive'), Text('Send'), Text('Settings')],
          ),
        ),
      );

      final serverUtils = ServerUtils(
        refFunc: () => ref,
        getState: () => throw StateError('unused'),
        getStateOrNull: () => null,
        setState: (_) {},
      );
      controller = ReceiveController(
        serverUtils,
        showWindow: () async {
          showCount++;
          if (shouldShowThrow) {
            throw StateError('windowManager unavailable');
          }
        },
      );
    }

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('localsend_on_show_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    testWidgets('does not show window when handed --hidden only', variant: windowsVariant, (tester) async {
      await mount(tester);

      await controller.onShow(HttpServerShowEvent(args: const ['--hidden']));
      await tester.pump();

      expect(showCount, 0);
      expect(ref.read(homePageControllerProvider).currentTab, HomeTab.receive);
      expect(ref.read(selectedSendingFilesProvider), isEmpty);
    });

    testWidgets('does not show window when handed --hidden with other flags only', variant: windowsVariant, (tester) async {
      await mount(tester);

      await controller.onShow(HttpServerShowEvent(args: const ['--hidden', '-v']));
      await tester.pump();

      expect(showCount, 0);
      expect(ref.read(homePageControllerProvider).currentTab, HomeTab.receive);
      expect(ref.read(selectedSendingFilesProvider), isEmpty);
    });

    testWidgets('shows window immediately for manual launch with empty args', variant: windowsVariant, (tester) async {
      await mount(tester);

      await controller.onShow(HttpServerShowEvent(args: const []));
      await tester.pump();

      expect(showCount, 1);
      expect(ref.read(homePageControllerProvider).currentTab, HomeTab.receive);
    });

    testWidgets('shows window immediately for manual launch with -v', variant: windowsVariant, (tester) async {
      await mount(tester);

      await controller.onShow(HttpServerShowEvent(args: const ['-v']));
      await tester.pump();

      expect(showCount, 1);
      expect(ref.read(homePageControllerProvider).currentTab, HomeTab.receive);
    });

    testWidgets('loads file, switches to Send tab, and shows window without --hidden', variant: windowsVariant, (tester) async {
      await mount(tester);
      final file = File(p.join(tempDir.path, 'sample.txt'))..writeAsStringSync('hello');

      await tester.runAsync(() => controller.onShow(HttpServerShowEvent(args: [file.path])));
      await tester.pump();

      expect(showCount, 1);
      expect(ref.read(homePageControllerProvider).currentTab, HomeTab.send);
      expect(ref.read(selectedSendingFilesProvider).map((f) => f.path), [file.path]);
    });

    testWidgets('loads directory, switches to Send tab, and shows window without --hidden', variant: windowsVariant, (tester) async {
      await mount(tester);
      final subDir = Directory(p.join(tempDir.path, 'folder'))..createSync();
      final file = File(p.join(subDir.path, 'nested.txt'))..writeAsStringSync('nested');

      await tester.runAsync(() => controller.onShow(HttpServerShowEvent(args: [subDir.path])));
      await tester.pump();

      expect(showCount, 1);
      expect(ref.read(homePageControllerProvider).currentTab, HomeTab.send);
      expect(ref.read(selectedSendingFilesProvider).map((f) => f.path), [file.path]);
    });

    testWidgets('shows window when --hidden is combined with a valid existing file', variant: windowsVariant, (tester) async {
      await mount(tester);
      final file = File(p.join(tempDir.path, 'attached.txt'))..writeAsStringSync('data');

      await tester.runAsync(() => controller.onShow(HttpServerShowEvent(args: ['--hidden', file.path])));
      await tester.pump();

      expect(showCount, 1);
      expect(ref.read(homePageControllerProvider).currentTab, HomeTab.send);
      expect(ref.read(selectedSendingFilesProvider).map((f) => f.path), [file.path]);
    });

    testWidgets('shows window when --hidden is combined with a valid directory', variant: windowsVariant, (tester) async {
      await mount(tester);
      final subDir = Directory(p.join(tempDir.path, 'bundle'))..createSync();
      final file = File(p.join(subDir.path, 'item.txt'))..writeAsStringSync('content');

      await tester.runAsync(() => controller.onShow(HttpServerShowEvent(args: ['--hidden', subDir.path])));
      await tester.pump();

      expect(showCount, 1);
      expect(ref.read(homePageControllerProvider).currentTab, HomeTab.send);
      expect(ref.read(selectedSendingFilesProvider).map((f) => f.path), [file.path]);
    });

    testWidgets('shows window when --hidden is combined with --text link payload', variant: windowsVariant, (tester) async {
      await mount(tester);

      await controller.onShow(HttpServerShowEvent(args: const ['--hidden', '--text', 'https://localsend.org']));
      await tester.pump();

      expect(showCount, 1);
      expect(ref.read(homePageControllerProvider).currentTab, HomeTab.send);
      expect(ref.read(selectedSendingFilesProvider), hasLength(1));
    });

    testWidgets('stays hidden when --hidden is combined with a nonexistent file path', variant: windowsVariant, (tester) async {
      await mount(tester);
      final missingPath = p.join(tempDir.path, 'does-not-exist.txt');

      await controller.onShow(HttpServerShowEvent(args: ['--hidden', missingPath]));
      await tester.pump();

      expect(showCount, 0);
      expect(ref.read(homePageControllerProvider).currentTab, HomeTab.receive);
      expect(ref.read(selectedSendingFilesProvider), isEmpty);
    });

    testWidgets('stays hidden when --hidden is combined with whitespace-only --text', variant: windowsVariant, (tester) async {
      await mount(tester);

      await controller.onShow(HttpServerShowEvent(args: const ['--hidden', '--text', '   ']));
      await tester.pump();

      expect(showCount, 0);
      expect(ref.read(homePageControllerProvider).currentTab, HomeTab.receive);
      expect(ref.read(selectedSendingFilesProvider), isEmpty);
    });

    testWidgets('shows window when --hidden partially loads payload before a later directory fails', variant: windowsVariant, (tester) async {
      await mount(tester);
      final failingDir = _FailingDirectory();

      await IOOverrides.runZoned(
        () => controller.onShow(HttpServerShowEvent(args: const ['--hidden', '--text', 'hello', 'failing-dir'])),
        createDirectory: (_) => failingDir,
      );
      await tester.pump();

      expect(showCount, 1);
      expect(ref.read(homePageControllerProvider).currentTab, HomeTab.send);
      expect(ref.read(selectedSendingFilesProvider), hasLength(1));
    });

    testWidgets('stays hidden and swallows argument loading errors for --hidden handover', variant: windowsVariant, (tester) async {
      await mount(tester);
      final failingDir = _FailingDirectory();

      await IOOverrides.runZoned(
        () => controller.onShow(HttpServerShowEvent(args: const ['--hidden', 'failing-dir'])),
        createDirectory: (_) => failingDir,
      );
      await tester.pump();

      expect(showCount, 0);
      expect(ref.read(homePageControllerProvider).currentTab, HomeTab.receive);
    });

    testWidgets('catches showWindow failures without throwing', variant: windowsVariant, (tester) async {
      await mount(tester);
      shouldShowThrow = true;

      await controller.onShow(HttpServerShowEvent(args: const []));
      await tester.pump();

      expect(showCount, 1);
    });

    testWidgets('ignores show events on non-desktop platforms', variant: androidVariant, (tester) async {
      await mount(tester);

      await controller.onShow(HttpServerShowEvent(args: const []));
      await tester.pump();

      expect(showCount, 0);
    });
  });
}
