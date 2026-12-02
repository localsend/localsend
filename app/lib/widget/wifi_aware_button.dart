import 'dart:io';

import 'package:flutter/material.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/network/wifi_aware_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';

class WifiAwareButton extends StatelessWidget {
  const WifiAwareButton({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch(wifiAwareProvider);
    if (state == WifiAwareState.unsupported) {
      return const SizedBox.shrink();
    }

    final label = t.wifiAware.title;
    final icon = Icon(state.enabled ? Icons.wifi_tethering : Icons.wifi_tethering_off);
    return OutlinedButton.icon(
      onPressed: () async => showDialog<void>(context: context, builder: (_) => const _WifiAwareDialog()),
      icon: icon,
      label: Text(label),
    );
  }
}

class _WifiAwareDialog extends StatefulWidget {
  const _WifiAwareDialog();

  @override
  State<_WifiAwareDialog> createState() => _WifiAwareDialogState();
}

class _WifiAwareDialogState extends State<_WifiAwareDialog> {
  bool _failed = false;

  @override
  Widget build(BuildContext context) {
    final state = context.watch(wifiAwareProvider);
    final serverReady = context.watch(serverProvider.select((server) => server != null && server.https && server.port > 0));
    final service = context.ref.notifier(wifiAwareProvider);
    return AlertDialog(
      title: Text(t.wifiAware.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(serverReady ? t.wifiAware.description : t.wifiAware.requiresEncryption),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(t.wifiAware.title),
            value: state.enabled,
            onChanged: serverReady && state != WifiAwareState.changing
                ? (enabled) async {
                    if (enabled) {
                      final started = await service.enable();
                      if (mounted) {
                        setState(() => _failed = !started);
                      }
                    } else {
                      setState(() => _failed = false);
                      await service.disable();
                    }
                  }
                : null,
          ),
          if (state == WifiAwareState.waiting) Text(t.wifiAware.waiting),
          if (state == WifiAwareState.unavailable) Text(t.wifiAware.retrying),
          if (_failed) Text(t.wifiAware.startFailed, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          if (Platform.isIOS && state.enabled)
            TextButton(
              onPressed: () async {
                final paired = await service.pair();
                if (!paired && mounted) {
                  setState(() => _failed = true);
                }
              },
              child: Text(t.wifiAware.pair),
            ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(t.general.done)),
      ],
    );
  }
}
