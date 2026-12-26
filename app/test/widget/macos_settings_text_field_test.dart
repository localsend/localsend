import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_app/widget/dialogs/text_field_tv.dart';
import 'package:localsend_app/widget/settings_entry.dart';
import 'package:refena_flutter/refena_flutter.dart';

void main() {
  const fields = {'deviceModel': 'Device model', 'port': 'Port', 'discoveryTimeout': 'Discovery Timeout', 'multicastGroup': 'Multicast address'};
  for (final entry in fields.entries) {
    testWidgets('${entry.key}: native creation and bidirectional values', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final controller = TextEditingController(text: 'initial');
      final calls = <MethodCall>[];
      Map<Object?, Object?>? created;
      MethodChannel? channel;
      String? edited;
      final before = FocusNode();
      final after = FocusNode();
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, (call) async {
        if (call.method == 'create') {
          final args = call.arguments as Map;
          created = const StandardMessageCodec().decodeMessage(ByteData.sublistView(args['params'] as Uint8List)) as Map<Object?, Object?>;
          channel = MethodChannel('localsend/settings-text-field/${args['id']}');
          messenger.setMockMethodCallHandler(channel!, (call) async {
            calls.add(call);
            return null;
          });
        }
        return null;
      });
      try {
        await tester.pumpWidget(
          RefenaScope(
            overrides: [tvProvider.overrideWithValue(false)],
            child: MaterialApp(
              theme: ThemeData(platform: TargetPlatform.macOS),
              home: Scaffold(
                body: Column(
                  children: [
                    TextButton(focusNode: before, onPressed: () {}, child: const Text('Before')),
                    SettingsEntry(
                      label: entry.value,
                      semantics: SettingsSemantics.nativeField,
                      child: TextFieldTv(macosFieldId: entry.key, name: entry.value, controller: controller, onChanged: (value) => edited = value),
                    ),
                    TextButton(focusNode: after, onPressed: () {}, child: const Text('After')),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(created, {'id': entry.key, 'name': entry.value, 'value': 'initial'});
        controller.text = 'programmatic';
        await tester.pump();
        expect((calls.last.arguments as Map)['value'], 'programmatic');
        Future<void> native(String method, dynamic value) async {
          await messenger.handlePlatformMessage(channel!.name, const StandardMethodCodec().encodeMethodCall(MethodCall(method, value)), (_) {});
          await tester.pump();
        }

        await native('focused', null);
        expect(calls.any((call) => call.method == 'focus'), isTrue);
        await native('changed', 'edited');
        expect(controller.text, 'edited');
        expect(edited, 'edited');
        await native('traverse', false);
        expect(calls.any((call) => call.method == 'blur'), isTrue);
        expect(after.hasFocus, isTrue);
        await native('focused', null);
        await native('traverse', true);
        expect(before.hasFocus, isTrue);
        await tester.pumpWidget(const SizedBox());
        final count = calls.length;
        controller.text = 'after disposal';
        await tester.pump();
        expect(calls.length, count);
      } finally {
        await tester.pumpWidget(const SizedBox());
        messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
        if (channel != null) messenger.setMockMethodCallHandler(channel!, null);
        controller.dispose();
        debugDefaultTargetPlatformOverride = null;
        before.dispose();
        after.dispose();
      }
    });
  }
  testWidgets('TV, non-macOS and unscoped fields retain the existing widget', (tester) async {
    final controller = TextEditingController(text: 'value');
    try {
      for (final scenario in [(true, TargetPlatform.macOS, 'port'), (false, TargetPlatform.android, 'port'), (false, TargetPlatform.macOS, null)]) {
        debugDefaultTargetPlatformOverride = scenario.$2;
        await tester.pumpWidget(
          RefenaScope(
            overrides: [tvProvider.overrideWithValue(scenario.$1)],
            child: MaterialApp(
              theme: ThemeData(platform: scenario.$2),
              home: Scaffold(
                body: TextFieldTv(name: 'Port', controller: controller, macosFieldId: scenario.$3),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(AppKitView), findsNothing);
        expect(find.byType(scenario.$1 ? TextButton : TextFormField), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      }
    } finally {
      debugDefaultTargetPlatformOverride = null;
      controller.dispose();
    }
  });
}
