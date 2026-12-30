import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_app/widget/big_button.dart';
import 'package:localsend_app/widget/dialogs/cannot_open_file_dialog.dart';
import 'package:localsend_app/widget/dialogs/file_name_input_dialog.dart';
import 'package:localsend_app/widget/dialogs/local_network_dialog.dart';
import 'package:localsend_app/widget/dialogs/quick_actions_dialog.dart';
import 'package:localsend_app/widget/dialogs/send_mode_help_dialog.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:routerino/routerino.dart';

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.vi));
  tearDown(() => LocaleSettings.setLocale(AppLocale.en));

  Future<void> pumpSmallScreen(WidgetTester tester, {double scale = 1.3, double keyboard = 0, Widget? body}) async {
    const size = Size(360, 640);
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      RefenaScope(
        overrides: [tvProvider.overrideWithValue(false)],
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQueryData(
              size: size,
              textScaler: TextScaler.linear(scale),
              viewInsets: EdgeInsets.only(bottom: keyboard),
            ),
            child: child!,
          ),
          home: Scaffold(body: body),
        ),
      ),
    );
  }

  Future<void> tapVisible(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    expect(target.hitTestable(), findsOneWidget);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('Quick actions wrap long labels and keep numbering options when switching modes', (tester) async {
    await pumpSmallScreen(tester, keyboard: 220);
    final context = tester.element(find.byType(Scaffold));
    final result = showDialog<void>(context: context, builder: (_) => const QuickActionsDialog());
    await tester.pumpAndSettle();
    await tapVisible(tester, find.byType(Checkbox).first);
    expect(find.textContaining('04.jpg'), findsOneWidget);
    await tapVisible(tester, find.text(t.dialogs.quickActions.random));
    expect(find.byType(Checkbox), findsNothing);
    await tapVisible(tester, find.text(t.dialogs.quickActions.counter));
    expect(find.textContaining('04.jpg'), findsOneWidget);
    await tapVisible(tester, find.text(t.general.cancel));
    await result;
  });

  testWidgets('The rename action stays reachable with a long original name and a keyboard', (tester) async {
    await pumpSmallScreen(tester, keyboard: 220);
    final name = 'Ảnh đi chơi ' * 12 + '01.jpg';
    final result = showDialog<String>(
      context: tester.element(find.byType(Scaffold)),
      builder: (_) => FileNameInputDialog(originalName: name, initialName: name),
    );
    await tester.pumpAndSettle();
    await tapVisible(tester, find.byType(TextFormField));
    await tapVisible(tester, find.text(t.general.cancel));
    expect(await result, isNull);
  });

  testWidgets('Send mode help keeps the last explanation and the close action reachable', (tester) async {
    await pumpSmallScreen(tester);
    final result = showDialog<void>(context: tester.element(find.byType(Scaffold)), builder: (_) => const SendModeHelpDialog());
    await tester.pumpAndSettle();
    final last = find.text(t.dialogs.sendModeHelp.link);
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    expect(last.hitTestable(), findsOneWidget);
    await tapVisible(tester, find.text(t.general.close));
    await result;
  });

  testWidgets('A long file path does not hide the bottom sheet close button', (tester) async {
    await pumpSmallScreen(tester, scale: 2);
    final context = tester.element(find.byType(Scaffold));
    final result = context.pushBottomSheet(() => CannotOpenFileDialog(path: 'Đà Nẵng/' * 16 + 'ảnh.jpg'));
    await tester.pumpAndSettle();
    await tapVisible(tester, find.text(t.general.close));
    await result;
    expect(find.byType(CannotOpenFileDialog), findsNothing);
  });

  testWidgets('Local network actions stay reachable with enlarged labels', (tester) async {
    await pumpSmallScreen(tester, scale: 2);
    final context = tester.element(find.byType(Scaffold));
    final result = context.pushBottomSheet(() => const LocalNetworkDialog());
    await tester.pumpAndSettle();
    final settings = find.text(t.dialogs.localNetworkUnauthorized.gotoSettings);
    await tester.ensureVisible(settings);
    await tester.pumpAndSettle();
    expect(settings.hitTestable(), findsOneWidget);
    await tapVisible(tester, find.text(t.general.close));
    await result;
    expect(find.byType(LocalNetworkDialog), findsNothing);
  });

  testWidgets('Picker buttons can grow with large text', (tester) async {
    var tapped = false;
    await pumpSmallScreen(
      tester,
      scale: 2,
      body: BigButton(icon: Icons.image, label: 'Ảnh', filled: true, onTap: () => tapped = true),
    );
    await tapVisible(tester, find.text('Ảnh'));
    expect(tapped, isTrue);
  });
}
