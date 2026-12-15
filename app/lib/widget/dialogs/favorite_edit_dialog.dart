import 'package:flutter/material.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/persistence/favorite_device.dart';
import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/http_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/widget/dialogs/error_dialog.dart';
import 'package:localsend_app/widget/dialogs/favorite_delete_dialog.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/rust/api/model.dart';
import 'package:localsend_isolates/util/rust.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:routerino/routerino.dart';

/// A dialog to add or edit a favorite device.
class FavoriteEditDialog extends StatefulWidget {
  final FavoriteDevice? favorite;
  final Device? prefilledDevice;

  const FavoriteEditDialog({
    this.favorite,
    this.prefilledDevice,
  });

  @override
  State<FavoriteEditDialog> createState() => _FavoriteEditDialogState();
}

class _FavoriteEditDialogState extends State<FavoriteEditDialog> with Refena {
  final _ipController = TextEditingController();
  final _portController = TextEditingController();
  final _aliasController = TextEditingController();
  bool _fetching = false;
  String? _error;
  String? _portError;

  @override
  void initState() {
    super.initState();

    _ipController.text = widget.prefilledDevice?.ip ?? widget.favorite?.ip ?? '';
    _aliasController.text = widget.prefilledDevice?.alias ?? widget.favorite?.alias ?? '';

    ensureRef((ref) {
      _portController.text =
          widget.prefilledDevice?.port.toString() ?? widget.favorite?.port.toString() ?? ref.read(settingsProvider).port.toString();
    });
  }

  @override
  void dispose() {
    _ipController.dispose();
    _portController.dispose();
    _aliasController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.favorite != null ? t.dialogs.favoriteEditDialog.titleEdit : t.dialogs.favoriteEditDialog.titleAdd),
      content: SingleChildScrollView(
        scrollDirection: Axis.vertical,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(t.dialogs.favoriteEditDialog.name),
            const SizedBox(height: 5),
            TextFormField(
              controller: _aliasController,
              decoration: InputDecoration(
                hintText: t.dialogs.favoriteEditDialog.auto,
              ),
              enabled: !_fetching,
            ),
            const SizedBox(height: 16),
            Text(t.dialogs.favoriteEditDialog.ip),
            const SizedBox(height: 5),
            TextFormField(
              controller: _ipController,
              autofocus: widget.favorite == null && widget.prefilledDevice == null,
              enabled: !_fetching,
            ),
            const SizedBox(height: 16),
            Text(t.dialogs.favoriteEditDialog.port),
            const SizedBox(height: 5),
            TextFormField(
              controller: _portController,
              decoration: InputDecoration(errorText: _portError),
              enabled: !_fetching,
              keyboardType: TextInputType.number,
            ),
            if (widget.favorite != null) ...[
              const SizedBox(height: 16),
              TextButton.icon(
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.warning,
                ),
                onPressed: () async {
                  final result = await showDialog<bool>(
                    context: context,
                    builder: (_) => FavoriteDeleteDialog(widget.favorite!),
                  );

                  if (context.mounted && result == true) {
                    await context.ref.redux(favoritesProvider).dispatchAsync(RemoveFavoriteAction(deviceFingerprint: widget.favorite!.fingerprint));
                    if (context.mounted) {
                      context.pop();
                    }
                  }
                },
                icon: const Icon(Icons.delete),
                label: Text(t.general.delete),
              ),
            ],
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Row(
                  children: [
                    Text(t.general.error, style: TextStyle(color: Theme.of(context).colorScheme.warning)),
                    if (_error != null) ...[
                      const SizedBox(width: 5),
                      InkWell(
                        onTap: () async {
                          await showDialog(
                            context: context,
                            builder: (_) => ErrorDialog(error: _error!),
                          );
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 5),
                          child: Icon(Icons.info, color: Theme.of(context).colorScheme.warning, size: 20),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => context.pop(),
          child: Text(t.general.cancel),
        ),
        FilledButton(
          onPressed: _fetching
              ? null
              : () async {
                  if (_ipController.text.isEmpty) {
                    return;
                  }

                  final port = int.tryParse(_portController.text);
                  if (port == null || port < 1 || port > 65535) {
                    setState(() => _portError = t.dialogs.favoriteEditDialog.invalidPort);
                    return;
                  }
                  setState(() => _portError = null);

                  if (widget.favorite != null) {
                    // Update existing favorite
                    final existingFavorite = widget.favorite!;
                    final trimmedNewAlias = _aliasController.text.trim();
                    if (trimmedNewAlias.isEmpty) {
                      return;
                    }

                    // Discovery may have refreshed this favorite's address while
                    // the dialog was open. Build the update from the live stored
                    // record so an alias-only edit does not revert a freshly
                    // discovered address, and only overwrite ip/port when the
                    // user actually edited them.
                    final currentFavorite = ref.read(favoritesProvider).where((e) => e.id == existingFavorite.id).firstOrNull ?? existingFavorite;
                    final userEditedAddress = _ipController.text != existingFavorite.ip || port != existingFavorite.port;

                    await ref
                        .redux(favoritesProvider)
                        .dispatchAsync(
                          UpdateFavoriteAction(
                            currentFavorite.copyWith(
                              alias: trimmedNewAlias,
                              customAlias: currentFavorite.customAlias || trimmedNewAlias != currentFavorite.alias,
                              ip: userEditedAddress ? _ipController.text : currentFavorite.ip,
                              port: userEditedAddress ? port : currentFavorite.port,
                              // Once the user types an address by hand, discovery must not
                              // overwrite it (e.g. for a peer reached over a pinned route/VPN).
                              customIp: currentFavorite.customIp || userEditedAddress,
                            ),
                          ),
                        );
                    if (context.mounted) {
                      context.pop();
                    }
                  } else {
                    // Add new favorite
                    final ip = _ipController.text;
                    final https = ref.read(settingsProvider).https;
                    setState(() {
                      _fetching = true;
                    });

                    try {
                      final payload = ref.read(deviceFullInfoProvider).toRegisterDto();
                      // A device picked from the list is already known by its fingerprint,
                      // so nobody else answering on its address may be saved in its place.
                      // An address typed in by hand is trusted on first use.
                      final knownFingerprint = widget.prefilledDevice?.fingerprint;
                      final http = ref.read(httpProvider);
                      final response = await (knownFingerprint != null ? http.pinnedTo(knownFingerprint) : http.discovery).register(
                        protocol: https ? ProtocolType.https : ProtocolType.http,
                        ip: ip,
                        port: port,
                        payload: payload,
                      );

                      // Without encryption there is no certificate to pin, so the claimed fingerprint is all there is to compare.
                      if (knownFingerprint != null && response.fingerprint != knownFingerprint) {
                        throw StateError('The device at $ip:$port is not the selected device.');
                      }

                      final name = _aliasController.text.trim();
                      // Pin the address only when the user changed it from the
                      // prefilled observed address (or typed it from scratch),
                      // so a favorite that was just discovered still auto-refreshes
                      // its ip/port on later rediscovery.
                      final prefilled = widget.prefilledDevice;
                      final customIp = prefilled == null || _ipController.text != prefilled.ip || port != prefilled.port;

                      await ref
                          .redux(favoritesProvider)
                          .dispatchAsync(
                            AddFavoriteAction(
                              FavoriteDevice.fromValues(
                                fingerprint: response.fingerprint,
                                ip: _ipController.text,
                                port: port,
                                alias: name.isEmpty ? response.body.alias : name,
                                customIp: customIp,
                              ),
                            ),
                          );

                      if (context.mounted) {
                        context.pop();
                      }
                    } catch (e) {
                      if (!mounted) {
                        // The dialog was closed while the request was running.
                        return;
                      }
                      setState(() {
                        _fetching = false;
                        _error = e.toString();
                      });
                    }
                  }
                },
          child: Text(t.general.confirm),
        ),
      ],
    );
  }
}
