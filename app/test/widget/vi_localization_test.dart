import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/pages/apk_picker_page.dart';
import 'package:localsend_app/provider/apk_provider.dart';
import 'package:localsend_app/widget/dialogs/history_clear_dialog.dart';
import 'package:refena_flutter/refena_flutter.dart';

void main() {
  setUp(() => LocaleSettings.setLocale(AppLocale.vi));
  tearDown(() => LocaleSettings.setLocale(AppLocale.en));

  test('Vietnamese transfer prompts keep the filename, port and action distinct', () async {
    final vi = await AppLocale.vi.build();
    expect(vi.general.cancel, 'Hủy');
    expect(vi.tray.closeWindows, 'Thoát');
    expect(vi.selectedFilesPage.deleteAll, 'Bỏ chọn tất cả');
    expect(vi.dialogs.cannotOpenFile.content(file: 'Ảnh hè 01.jpg'), contains('Ảnh hè 01.jpg'));
    expect(vi.settingsTab.network.portWarning(defaultPort: 53317), contains('53317'));
    expect(vi.settingsTab.receive.requirePin, vi.webSharePage.requirePin);
    expect(vi.receiveOptionsPage.destination, vi.settingsTab.receive.destination);
  });

  test('APK actions include the selected count in Vietnamese and English', () async {
    final vi = await AppLocale.vi.build();
    final en = await AppLocale.en.build();
    expect(vi.apkPickerPage.addApps(n: 1), 'Thêm 1 ứng dụng');
    expect(vi.apkPickerPage.addApps(n: 12), 'Thêm 12 ứng dụng');
    expect(en.apkPickerPage.addApps(n: 1), 'Add 1 App');
    expect(en.apkPickerPage.addApps(n: 12), 'Add 12 Apps');
  });

  test('Existing locales can fall back to English for newly extracted labels', () async {
    for (final locale in AppLocale.values) {
      final strings = await locale.build();
      expect(strings.apkPickerPage.selectMultiple, isNotEmpty);
      expect(strings.apkPickerPage.addApps(n: 3), contains('3'));
      expect(strings.aboutPage.sourceCode(host: 'Codeberg'), contains('Codeberg'));
      expect(strings.dialogs.favoriteDialog.mismatch(address: '192.0.2.1:53317'), contains('192.0.2.1:53317'));
    }
  });

  testWidgets('Vietnamese history dialog distinguishes cancel from delete', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: HistoryClearDialog())));
    expect(find.widgetWithText(TextButton, 'Hủy'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Xóa'), findsOneWidget);
  });

  testWidgets('Vietnamese APK selection fits a narrow screen with enlarged text', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      RefenaScope(
        overrides: [apkProvider.overrideWithBuilder((ref) => const AsyncValue.data([]))],
        child: MaterialApp(
          theme: ThemeData(inputDecorationTheme: const InputDecorationTheme(fillColor: Colors.white)),
          home: const MediaQuery(
            data: MediaQueryData(size: Size(320, 640), textScaler: TextScaler.linear(1.3)),
            child: ApkPickerPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Chọn nhiều ứng dụng'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
