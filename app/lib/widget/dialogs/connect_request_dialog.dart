import 'package:flutter/material.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/util/device_type_ext.dart';
import 'package:localsend_isolates/model/device.dart';

class ConnectRequestDecision {
  final bool accepted;
  final bool addToFavorites;

  const ConnectRequestDecision({
    required this.accepted,
    this.addToFavorites = false,
  });
}

class ConnectRequestDialog extends StatefulWidget {
  final Device device;
  final bool isAlreadyFavorite;

  const ConnectRequestDialog({
    required this.device,
    required this.isAlreadyFavorite,
    super.key,
  });

  @override
  State<ConnectRequestDialog> createState() => _ConnectRequestDialogState();
}

class _ConnectRequestDialogState extends State<ConnectRequestDialog> {
  bool _addToFavorites = true;

  @override
  Widget build(BuildContext context) {
    final labels = t.dialogs.connectRequest;
    return AlertDialog(
      title: Row(
        children: [
          Icon(widget.device.deviceType.icon),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              labels.title,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            labels.wantsToConnect(
              alias: widget.device.alias,
              ip: widget.device.ip ?? labels.unknownIp,
            ),
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          const SizedBox(height: 10),
          Text(
            labels.benefits,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (!widget.isAlreadyFavorite) ...[
            const SizedBox(height: 12),
            CheckboxListTile(
              value: _addToFavorites,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(labels.addToFavorites),
              onChanged: (v) => setState(() => _addToFavorites = v ?? false),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(
            const ConnectRequestDecision(accepted: false),
          ),
          child: Text(labels.decline),
        ),
        ElevatedButton.icon(
          onPressed: () => Navigator.of(context).pop(
            ConnectRequestDecision(
              accepted: true,
              addToFavorites: !widget.isAlreadyFavorite && _addToFavorites,
            ),
          ),
          icon: const Icon(Icons.link),
          label: Text(labels.connect),
        ),
      ],
    );
  }
}
