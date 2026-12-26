import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_app/util/device_type_ext.dart';
import 'package:localsend_app/widget/custom_dropdown_button.dart';
import 'package:localsend_app/widget/labeled_checkbox.dart';
import 'package:localsend_app/widget/settings_entry.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:refena_flutter/refena_flutter.dart';

void main() {
  group('SettingsEntry semantics', () {
    testWidgets('combines a setting name with its switch state and action', (tester) async {
      final handle = tester.ensureSemantics();
      var value = false;

      await tester.pumpWidget(
        _testApp(
          StatefulBuilder(
            builder: (context, setState) {
              return SettingsEntry(
                label: 'Allow uploads',
                child: Switch(
                  value: value,
                  onChanged: (newValue) => setState(() => value = newValue),
                ),
              );
            },
          ),
        ),
      );

      var node = _semanticsNode('Allow uploads');
      expect(
        node,
        isSemantics(
          label: 'Allow uploads',
          hasToggledState: true,
          isToggled: false,
          hasEnabledState: true,
          isEnabled: true,
          isFocusable: true,
          hasFocusAction: true,
          hasTapAction: true,
        ),
      );

      tester.semantics.tap(find.semantics.byLabel('Allow uploads'));
      await tester.pump();

      expect(value, isTrue);
      node = _semanticsNode('Allow uploads');
      expect(node, isSemantics(hasToggledState: true, isToggled: true));
      handle.dispose();
    });

    testWidgets('combines a setting name with a button value and role', (tester) async {
      final handle = tester.ensureSemantics();
      var activations = 0;

      await tester.pumpWidget(
        _testApp(
          SettingsEntry(
            label: 'Language',
            child: TextButton(
              onPressed: () => activations++,
              child: const Text('English'),
            ),
          ),
        ),
      );

      final node = _semanticsNode('Language');
      expect(
        node,
        isSemantics(
          label: 'Language\nEnglish',
          isButton: true,
          hasEnabledState: true,
          isEnabled: true,
          isFocusable: true,
          hasFocusAction: true,
          hasTapAction: true,
        ),
      );

      tester.semantics.tap(find.semantics.byLabel('English'));
      await tester.pump();

      expect(activations, 1);
      handle.dispose();
    });

    testWidgets('keeps a text field label, current value, role, and actions together', (tester) async {
      final handle = tester.ensureSemantics();
      final controller = TextEditingController(text: '53317');

      await tester.pumpWidget(
        _testApp(
          SettingsEntry(
            label: 'Port',
            child: TextFormField(controller: controller),
          ),
        ),
      );

      expect(
        _semanticsNode('Port'),
        isSemantics(
          label: 'Port',
          value: '53317',
          isTextField: true,
          hasEnabledState: true,
          isEnabled: true,
          isFocusable: true,
          hasFocusAction: true,
          hasTapAction: true,
        ),
      );
      controller.dispose();
      handle.dispose();
    });

    testWidgets('announces an icon-only dropdown current value', (tester) async {
      final handle = tester.ensureSemantics();

      await tester.pumpWidget(
        _testApp(
          SettingsEntry(
            label: 'Device type',
            child: CustomDropdownButton<DeviceType>(
              value: DeviceType.mobile,
              items: [
                DropdownMenuItem(
                  value: DeviceType.mobile,
                  child: Icon(DeviceType.mobile.icon, semanticLabel: DeviceType.mobile.accessibleName),
                ),
              ],
              onChanged: (_) {},
            ),
          ),
        ),
      );

      expect(
        _semanticsNode('Device type\nMobile device'),
        isSemantics(
          label: 'Device type\nMobile device',
          isButton: true,
          isFocusable: true,
          hasExpandedState: true,
          isExpanded: false,
          hasFocusAction: true,
          hasTapAction: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('keeps the disabled setting name, reason and switch state without a tap action', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _testApp(
          const SettingsEntry(
            label: 'Always on top',
            description: 'Unavailable on Wayland',
            child: Switch(value: false, onChanged: null),
          ),
        ),
      );

      expect(
        _semanticsNode('Always on top\nUnavailable on Wayland'),
        isSemantics(hasToggledState: true, isToggled: false, hasEnabledState: true, isEnabled: false, hasTapAction: false),
      );
      handle.dispose();
    });

    for (final online in [true, false]) {
      testWidgets('server actions are independent when online is $online', (tester) async {
        final handle = tester.ensureSemantics();
        final actions = <String>[];
        final label = online ? 'Server' : 'Server (offline)';
        final primary = online ? 'Restart' : 'Start';
        await tester.pumpWidget(
          _testApp(
            SettingsEntry(
              label: label,
              semantics: SettingsSemantics.group,
              child: ServerActions(
                onStart: () => actions.add('Start'),
                onRestart: () => actions.add('Restart'),
                onStop: online ? () => actions.add('Stop') : null,
              ),
            ),
          ),
        );

        expect(_semanticsNode(label), isSemantics(label: label, hasTapAction: false));
        expect(_semanticsNode(primary), isSemantics(label: primary, isButton: true, hasTapAction: true));
        expect(
          _semanticsNode('Stop'),
          isSemantics(label: 'Stop', isButton: true, hasEnabledState: true, isEnabled: online, hasTapAction: online),
        );
        tester.semantics.tap(find.semantics.byLabel(primary));
        if (online) {
          tester.semantics.tap(find.semantics.byLabel('Stop'));
        }
        await tester.pump();
        expect(actions, [primary, if (online) 'Stop']);
        handle.dispose();
      });
    }
  });

  group('LabeledCheckbox semantics', () {
    for (final labelFirst in [false, true]) {
      testWidgets('associates the label when labelFirst is $labelFirst', (tester) async {
        final handle = tester.ensureSemantics();
        bool? changedValue;

        await tester.pumpWidget(
          _testApp(
            LabeledCheckbox(
              label: 'Advanced settings',
              value: true,
              labelFirst: labelFirst,
              onChanged: (value) => changedValue = value,
            ),
          ),
        );

        final node = _semanticsNode('Advanced settings');
        expect(
          node,
          isSemantics(
            label: 'Advanced settings',
            hasCheckedState: true,
            isChecked: true,
            hasEnabledState: true,
            isEnabled: true,
            isFocusable: true,
            hasFocusAction: true,
            hasTapAction: true,
          ),
        );

        tester.semantics.tap(find.semantics.byLabel('Advanced settings'));
        await tester.pump();

        expect(changedValue, isFalse);
        handle.dispose();
      });
    }
  });
}

SemanticsNode _semanticsNode(Pattern label) {
  return find.semantics.byLabel(label).evaluate().single;
}

Widget _testApp(Widget child) {
  return RefenaScope(
    overrides: [tvProvider.overrideWithValue(false)],
    child: MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 400,
            child: child,
          ),
        ),
      ),
    ),
  );
}
