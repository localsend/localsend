import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/pages/home_page.dart';
import 'package:localsend_app/pages/home_page_controller.dart';
import 'package:localsend_app/provider/app_arguments_provider.dart';
import 'package:localsend_app/widget/dialogs/loading_dialog.dart';
import 'package:refena_flutter/addons.dart';
import 'package:refena_flutter/refena_flutter.dart';

class _SlowDirectory extends Fake implements Directory {
  final entries = StreamController<FileSystemEntity>();

  @override
  bool existsSync() => true;

  @override
  Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) => entries.stream;
}

void main() {
  late RefenaContainer ref;

  Future<void> mount(WidgetTester tester) async {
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
  }

  Future<void> importDirectory(_SlowDirectory directory) {
    return IOOverrides.runZoned(
      () => ref.global.dispatchAsync(HandleAppStartArgumentsAction(args: ['slow-directory'])),
      createDirectory: (_) => directory,
    );
  }

  testWidgets('shows progress for a slow file handoff, then selects the Send tab', (tester) async {
    await mount(tester);
    final directory = _SlowDirectory();
    final loading = importDirectory(directory);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    expect(find.byType(LoadingDialog), findsOneWidget);
    await directory.entries.close();
    await loading;
    await tester.pumpAndSettle();
    expect(find.byType(LoadingDialog), findsNothing);
    expect(ref.read(homePageControllerProvider).currentTab, HomeTab.send);
  });

  testWidgets('a failed handoff removes its progress without dismissing another dialog', (tester) async {
    await mount(tester);
    final directory = _SlowDirectory();
    final result = expectLater(importDirectory(directory), throwsA(isA<FileSystemException>()));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(find.byType(LoadingDialog), findsOneWidget);

    final navigator = ref.read(navigationProvider).key.currentState!;
    unawaited(
      showDialog<void>(
        context: navigator.context,
        builder: (_) => const AlertDialog(title: Text('Another dialog')),
      ),
    );
    await tester.pump();
    directory.entries.addError(const FileSystemException('Directory unavailable'));
    await directory.entries.close();
    await result;
    await tester.pumpAndSettle();

    expect(find.text('Another dialog'), findsOneWidget);
    expect(find.byType(LoadingDialog, skipOffstage: false), findsNothing);
    expect(ref.read(homePageControllerProvider).currentTab, HomeTab.receive);
  });

  testWidgets('a launch without a selection leaves the current tab visible', (tester) async {
    await mount(tester);
    await ref.global.dispatchAsync(HandleAppStartArgumentsAction(args: ['--hidden']));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(LoadingDialog), findsNothing);
    expect(ref.read(homePageControllerProvider).currentTab, HomeTab.receive);
  });

  testWidgets('LoadingDialog spinner is unaffected by reduced timeDilation', (tester) async {
    timeDilation = 0.00001;
    try {
      await tester.pumpWidget(const MaterialApp(home: LoadingDialog()));
      await tester.pump(const Duration(milliseconds: 16));
      final controller = tester.widget<CircularProgressIndicator>(find.byType(CircularProgressIndicator)).controller!;
      final startValue = controller.value;

      await tester.pump(const Duration(milliseconds: 500));
      final expectedDelta = 500 * 1000 / CircularProgressIndicator.defaultAnimationDuration.inMicroseconds;
      expect(controller.value - startValue, closeTo(expectedDelta, 1e-6));
    } finally {
      timeDilation = 1.0;
    }
  });
}
