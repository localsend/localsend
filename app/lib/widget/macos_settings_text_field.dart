import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Native editing for the four macOS settings whose Flutter field attributes
/// are absent from the AppKit accessibility tree before editing starts.
class MacosSettingsTextField extends StatefulWidget {
  final String fieldId;
  final String name;
  final TextEditingController controller;
  final ValueChanged<String>? onChanged;
  const MacosSettingsTextField({required this.fieldId, required this.name, required this.controller, this.onChanged, super.key});
  @override
  State<MacosSettingsTextField> createState() => _MacosSettingsTextFieldState();
}

class _MacosSettingsTextFieldState extends State<MacosSettingsTextField> {
  MethodChannel? _channel;
  bool _nativeEdit = false;
  final FocusNode _focus = FocusNode(debugLabel: 'macOS settings field');
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_update);
  }

  @override
  void didUpdateWidget(MacosSettingsTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_update);
      widget.controller.addListener(_update);
    }
    _update();
  }

  Future<void> _send(String method, [Object? arguments]) async {
    final channel = _channel;
    if (!mounted || channel == null) return;
    try {
      await channel.invokeMethod<void>(method, arguments);
    } catch (error, stack) {
      // Disposal can race an already dispatched platform message. Otherwise,
      // report failures instead of hiding a broken native binding.
      if (mounted && _channel == channel) {
        FlutterError.reportError(FlutterErrorDetails(exception: error, stack: stack, library: 'LocalSend macOS settings field'));
      }
    }
  }

  void _update() {
    if (!mounted) return;
    if (!_nativeEdit) {
      unawaited(_send('update', {'name': widget.name, 'value': widget.controller.text}));
    }
  }

  void _created(int id) {
    if (!mounted) return;
    final channel = MethodChannel('localsend/settings-text-field/$id');
    _channel = channel;
    channel.setMethodCallHandler((call) async {
      if (!mounted || _channel != channel) return;
      if (call.method == 'focused') {
        _focus.requestFocus();
        return;
      }
      if (call.method == 'blurred') {
        _focus.unfocus();
        return;
      }
      if (call.method == 'traverse') {
        if (call.arguments == true) {
          _focus.previousFocus();
        } else {
          _focus.nextFocus();
        }
        return;
      }
      if (call.method != 'changed' || call.arguments is! String) return;
      final value = call.arguments as String;
      _nativeEdit = true;
      try {
        widget.controller.value = TextEditingValue(
          text: value,
          selection: TextSelection.collapsed(offset: value.length),
        );
      } finally {
        _nativeEdit = false;
      }
      widget.onChanged?.call(value);
      if (mounted) _update();
    });
    _update();
    if (_focus.hasFocus) unawaited(_send('focus'));
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) {
      throw UnsupportedError('MacosSettingsTextField requires native macOS');
    }
    return SizedBox(
      height: 48,
      child: Focus(
        focusNode: _focus,
        onFocusChange: (focused) {
          unawaited(_send(focused ? 'focus' : 'blur'));
        },
        child: ExcludeFocus(
          child: AppKitView(
            viewType: 'localsend/settings-text-field',
            creationParams: {'id': widget.fieldId, 'name': widget.name, 'value': widget.controller.text},
            creationParamsCodec: const StandardMessageCodec(),
            onPlatformViewCreated: _created,
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    widget.controller.removeListener(_update);
    _channel?.setMethodCallHandler(null);
    _channel = null;
    _focus.dispose();
    super.dispose();
  }
}
