import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/state/server/web_share_state.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/security_provider.dart';
import 'package:localsend_app/util/security_helper.dart';
import 'package:localsend_app/util/ui/snackbar.dart';
import 'package:localsend_app/widget/responsive_list_view.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/util/rust.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// Lets the user replace LocalSend's self-signed TLS identity with a custom
/// certificate and private key.
///
/// The certificate is used for both HTTPS server and client connections, so it
/// also becomes the device's fingerprint.
class TlsCertificatePage extends StatefulWidget {
  const TlsCertificatePage();

  @override
  State<TlsCertificatePage> createState() => _TlsCertificatePageState();
}

class _TlsCertificatePageState extends State<TlsCertificatePage> {
  String? _certificate;
  String? _certificateName;
  String? _privateKey;
  String? _privateKeyName;
  String? _error;
  bool _busy = false;

  Future<void> _pickFile({required bool isCertificate}) async {
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['pem', 'crt', 'cer', 'key'],
        withData: true,
      );
      if (!mounted || result == null || result.files.isEmpty) {
        return;
      }

      final file = result.files.single;
      var bytes = file.bytes;
      if (bytes == null && file.path != null) {
        bytes = await File(file.path!).readAsBytes();
      }
      if (bytes == null) {
        throw Exception('No file content');
      }

      final content = utf8.decode(bytes);
      if (!mounted) {
        return;
      }
      setState(() {
        _error = null;
        if (isCertificate) {
          _certificate = content;
          _certificateName = file.name;
        } else {
          _privateKey = content;
          _privateKeyName = file.name;
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() => _error = t.tlsCertificatePage.readError(error: e.humanErrorMessage));
      }
    }
  }

  Future<void> _apply() async {
    final certificate = _certificate;
    final privateKey = _privateKey;
    if (certificate == null || privateKey == null) {
      return;
    }

    // Validate before stopping a running server.
    try {
      await securityContextFromCertificate(certificate: certificate, privateKey: privateKey);
    } catch (e) {
      if (mounted) {
        setState(() => _error = t.tlsCertificatePage.invalidError(error: e.humanErrorMessage));
      }
      return;
    }
    if (!mounted) {
      return;
    }

    final success = await _changeCertificate(
      mutate: () async {
        await context
            .redux(securityProvider)
            .dispatchAsync(
              ApplyCustomTlsCertificateAction(
                certificate: certificate,
                privateKey: privateKey,
              ),
            );
        _restartDiscovery();
      },
      successMessage: t.tlsCertificatePage.success,
    );
    if (success && mounted) {
      setState(() {
        _certificate = null;
        _certificateName = null;
        _privateKey = null;
        _privateKeyName = null;
      });
    }
  }

  Future<void> _reset() async {
    await _changeCertificate(
      mutate: () async {
        await context.redux(securityProvider).dispatchAsync(UseDefaultTlsCertificateAction());
        _restartDiscovery();
      },
      successMessage: t.tlsCertificatePage.resetSuccess,
    );
  }

  /// Applies a certificate change and restarts the server if it was running.
  ///
  /// Changing the TLS identity while the old server keeps serving would leave
  /// the server and discovery using different certificates.
  Future<bool> _changeCertificate({
    required Future<void> Function() mutate,
    required String successMessage,
  }) async {
    final serverState = context.read(serverProvider);
    final wasRunning = serverState != null;
    if (wasRunning) {
      final confirmed = await _showRestartConfirm();
      if (confirmed != true || !mounted) {
        return false;
      }
    }

    if (mounted) {
      setState(() {
        _busy = true;
        _error = null;
      });
    }

    var succeeded = false;
    var restartFailed = false;
    try {
      if (wasRunning) {
        await context.notifier(serverProvider).stopServer();
      }
      if (!mounted) {
        return false;
      }
      await mutate();
      if (!mounted) {
        return false;
      }

      if (wasRunning) {
        try {
          await context
              .notifier(serverProvider)
              .startServer(
                alias: serverState.alias,
                port: serverState.port,
                https: serverState.https,
                web: _withoutWebSessions(serverState.web),
              );
        } catch (e) {
          restartFailed = true;
          if (mounted) {
            setState(() => _error = t.tlsCertificatePage.restartError(error: e.humanErrorMessage));
          }
        }
      }
      succeeded = !restartFailed;
    } catch (e) {
      if (mounted) {
        setState(() => _error = t.tlsCertificatePage.changeError(error: e.humanErrorMessage));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }

    if (succeeded && mounted) {
      context.showSnackBar(successMessage);
    }
    return succeeded;
  }

  Future<bool?> _showRestartConfirm() {
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t.tlsCertificatePage.restartConfirmTitle),
        content: Text(t.tlsCertificatePage.restartConfirmContent),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(t.general.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(t.general.confirm),
          ),
        ],
      ),
    );
  }

  /// Discovery keeps the certificate it was started with; rebind it so that
  /// announcements and register requests use the new TLS identity.
  void _restartDiscovery() {
    if (context.read(parentIsolateProvider).discovery != null) {
      context.redux(parentIsolateProvider).dispatch(IsolateDiscoveryRestartAction());
    }
  }

  WebShareState? _withoutWebSessions(WebShareState? web) {
    return switch (web) {
      // Web download sessions do not survive a server restart.
      WebShareDownload(:final state, :final pin) => WebShareDownload(
        state: state.copyWith(sessions: {}),
        pin: pin,
      ),
      final other => other,
    };
  }

  @override
  Widget build(BuildContext context) {
    final securityContext = context.watch(securityProvider);
    final isCustom = context.read(persistenceProvider).getCustomSecurityContext() != null;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: Text(t.tlsCertificatePage.title)),
      body: ResponsiveListView(
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 20),
        children: [
          Text(t.tlsCertificatePage.info),
          const SizedBox(height: 20),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(t.tlsCertificatePage.current, style: theme.textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Text(
                    isCustom ? t.tlsCertificatePage.customCertificate : t.tlsCertificatePage.defaultCertificate,
                    style: theme.textTheme.bodyLarge,
                  ),
                  const SizedBox(height: 8),
                  Text(t.tlsCertificatePage.fingerprint, style: theme.textTheme.bodySmall),
                  const SizedBox(height: 4),
                  SelectableText(securityContext.certificateHash),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          Card(
            child: ListTile(
              leading: const Icon(Icons.description_outlined),
              title: Text(t.tlsCertificatePage.certificateFile),
              subtitle: Text(_certificateName ?? t.tlsCertificatePage.notSelected),
              onTap: _busy ? null : () => _pickFile(isCertificate: true),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.key_outlined),
              title: Text(t.tlsCertificatePage.privateKeyFile),
              subtitle: Text(_privateKeyName ?? t.tlsCertificatePage.notSelected),
              onTap: _busy ? null : () => _pickFile(isCertificate: false),
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 15),
              child: Text(
                _error!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          const SizedBox(height: 20),
          FilledButton(
            onPressed: _busy || _certificate == null || _privateKey == null ? null : _apply,
            child: Text(t.tlsCertificatePage.apply),
          ),
          const SizedBox(height: 10),
          OutlinedButton(
            onPressed: _busy || !isCustom ? null : _reset,
            child: Text(t.tlsCertificatePage.useDefault),
          ),
        ],
      ),
    );
  }
}
