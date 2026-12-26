import 'package:flutter/material.dart';
import 'package:localsend_app/widget/custom_checkbox.dart';

class LabeledCheckbox extends StatelessWidget {
  final String label;
  final bool value;
  final ValueChanged<bool?> onChanged;
  final bool labelFirst;

  const LabeledCheckbox({
    required this.label,
    required this.value,
    required this.onChanged,
    this.labelFirst = false,
  });

  @override
  Widget build(BuildContext context) {
    final checkbox = CustomCheckbox(value: value, onChanged: onChanged);
    final text = Text(label);
    return MergeSemantics(
      child: Row(
        children: [
          labelFirst ? text : checkbox,
          const SizedBox(width: 5),
          labelFirst ? checkbox : text,
        ],
      ),
    );
  }
}
