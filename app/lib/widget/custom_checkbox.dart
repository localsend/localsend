import 'package:flutter/material.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:localsend_app/widget/tv_focus_ring.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// A [Checkbox] with a focus ring on TV.
class CustomCheckbox extends StatelessWidget {
  final bool value;
  final ValueChanged<bool?>? onChanged;
  final Color? activeColor;
  final Color? checkColor;

  const CustomCheckbox({
    required this.value,
    required this.onChanged,
    this.activeColor,
    this.checkColor,
  });

  @override
  Widget build(BuildContext context) {
    return TvFocusRing.around(
      shape: const CircleBorder(),
      child: Checkbox(
        value: value,
        onChanged: onChanged,
        activeColor: activeColor,
        checkColor: checkColor,
        // The ring surrounds the whole tap target, so the focus highlight fills it instead of leaving a gap.
        splashRadius: context.watch(tvProvider) ? kMinInteractiveDimension / 2 : null,
      ),
    );
  }
}
