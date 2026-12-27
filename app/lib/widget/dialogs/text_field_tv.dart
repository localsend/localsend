import 'package:flutter/material.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/provider/tv_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:routerino/routerino.dart';

/// A normal [TextFormField] on mobile and desktop.
/// A button which opens a dialog on Android TV
class TextFieldTv extends StatefulWidget {
  final String name;
  final TextEditingController controller;
  final ValueChanged<String>? onChanged;
  final FormFieldValidator<String>? validator;
  final VoidCallback? onDelete;

  const TextFieldTv({
    required this.name,
    required this.controller,
    this.onChanged,
    this.validator,
    this.onDelete,
  });

  @override
  State<TextFieldTv> createState() => _TextFieldTvState();
}

class _TextFieldTvState extends State<TextFieldTv> with Refena {
  @override
  Widget build(BuildContext context) {
    final isTv = ref.watch(tvProvider);

    if (isTv) {
      return TextButton(
        style: TextButton.styleFrom(
          backgroundColor: Theme.of(context).inputDecorationTheme.fillColor,
          shape: RoundedRectangleBorder(borderRadius: Theme.of(context).inputDecorationTheme.borderRadius),
          foregroundColor: Theme.of(context).colorScheme.onSurface,
        ),
        onPressed: () async {
          final validator = widget.validator;
          final formKey = GlobalKey<FormFieldState<String>>();
          await showDialog(
            context: context,
            builder: (context) {
              void confirm() {
                if (formKey.currentState?.validate() != true) return;
                if (validator != null) {
                  final value = formKey.currentState!.value!;
                  widget.controller.text = value;
                  widget.onChanged?.call(value);
                }
                context.pop();
              }

              return AlertDialog(
                title: Text(widget.name),
                content: TextFormField(
                  key: formKey,
                  controller: validator == null ? widget.controller : null,
                  initialValue: validator == null ? null : widget.controller.text,
                  textAlign: TextAlign.center,
                  onChanged: validator == null ? widget.onChanged : null,
                  validator: widget.validator,
                  autovalidateMode: widget.validator == null ? null : AutovalidateMode.onUserInteraction,
                  autofocus: true,
                  onFieldSubmitted: (_) => confirm(),
                ),
                actions: [
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.primary,
                      foregroundColor: Theme.of(context).colorScheme.onPrimary,
                    ),
                    onPressed: confirm,
                    child: Text(t.general.confirm),
                  ),
                ],
              );
            },
          );
          if (mounted && validator != null) setState(() {});
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Text(widget.controller.text, style: Theme.of(context).textTheme.titleMedium),
        ),
      );
    } else {
      return TextFormField(
        controller: widget.controller,
        textAlign: TextAlign.center,
        onChanged: widget.onChanged,
        validator: widget.validator,
        autovalidateMode: widget.validator == null ? null : AutovalidateMode.onUserInteraction,
        decoration: InputDecoration(
          errorMaxLines: 4,
          suffixIcon: widget.onDelete != null
              ? IconButton(
                  icon: Icon(Icons.clear),
                  onPressed: () {
                    widget.onDelete?.call();
                  },
                )
              : null,
        ),
      );
    }
  }
}
