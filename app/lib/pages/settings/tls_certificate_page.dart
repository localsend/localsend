import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/security_provider.dart';
import 'package:localsend_app/util/custom_tls_loader.dart';
import 'package:localsend_app/util/native/macos_channel.dart';
import 'package:localsend_app/util/security_helper.dart';
import 'package:localsend_app/util/ui/snackbar.dart';
import 'package:localsend_app/widget/responsive_list_view.dart';
import 'package:localsend_isolates/util/rust.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// Lets the user configure a certificate for the "Share via link" pages only.
///
/// Only the file paths are persisted. The certificate and private key are read
/// from disk when a link-share server starts; all other TLS connections keep
/// using the generated self-signed device identity.
class TlsCertificatePage extends StatefulWidget {
  const TlsCertificatePage();

  @override
  State<TlsCertificatePage> createState() => _TlsCertificatePageState();
}

class _TlsCertificatePageState extends State<TlsCertificatePage> {
  String? _certificatePath;
  String? _privateKeyPath;
  String? _customFingerprint;
  String? _error;
  bool _useCertificateHostnames = false;
  bool _busy = false;
  int _configGeneration = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      final persistence = context.read(persistenceProvider);
      setState(() {
        _certificatePath = persistence.getCustomTlsCertificatePath();
        _privateKeyPath = persistence.getCustomTlsPrivateKeyPath();
        _useCertificateHostnames = persistence.getCustomTlsUseCertificateHostnames();
      });
      // Show the fingerprint of the saved certificate if it can be read.
      unawaited(_refreshFingerprint());
    });
  }

  Future<void> _refreshFingerprint() async {
    final certificatePath = _certificatePath;
    final privateKeyPath = _privateKeyPath;
    if (certificatePath == null || privateKeyPath == null) {
      return;
    }
    final generation = _configGeneration;
    try {
      final identity = await readCustomTlsIdentity(
        certificatePath: certificatePath,
        privateKeyPath: privateKeyPath,
      );
      if (!mounted || generation != _configGeneration) {
        return;
      }
      setState(() => _customFingerprint = identity.certificateHash);
    } catch (e) {
      if (mounted && generation == _configGeneration) {
        setState(() => _error = t.tlsCertificatePage.invalidError(error: e.humanErrorMessage));
      }
    }
  }

  Future<void> _pickFile({required bool isCertificate}) async {
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['pem', 'crt', 'cer', 'key'],
      );
      if (!mounted || result == null || result.files.isEmpty) {
        return;
      }

      final path = result.files.single.path;
      if (path == null) {
        throw Exception('The selected file has no filesystem path');
      }
      setState(() {
        _configGeneration++;
        _error = null;
        if (isCertificate) {
          _certificatePath = path;
        } else {
          _privateKeyPath = path;
        }
      });
    } catch (e) {
      if (mounted) {
        setState(() => _error = t.tlsCertificatePage.readError(error: e.humanErrorMessage));
      }
    }
  }

  Future<void> _apply() async {
    final certificatePath = _certificatePath;
    final privateKeyPath = _privateKeyPath;
    if (certificatePath == null || privateKeyPath == null) {
      return;
    }

    final persistence = context.read(persistenceProvider);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // Validate that the files can be read and that the key belongs to the
      // leaf certificate before saving only their paths.
      final identity = await readCustomTlsIdentity(
        certificatePath: certificatePath,
        privateKeyPath: privateKeyPath,
      );
      final validity = await certificateValidity(identity.certificate);
      if (!validity.validNow) {
        if (!mounted) {
          return;
        }
        final confirmed = await _showExpiredConfirm(validity.notAfter.toInt());
        if (confirmed != true) {
          return;
        }
      }
      final previousCertificatePath = persistence.getCustomTlsCertificatePath();
      final previousPrivateKeyPath = persistence.getCustomTlsPrivateKeyPath();
      try {
        await persistence.setCustomTlsCertificatePaths(
          certificatePath: certificatePath,
          privateKeyPath: privateKeyPath,
        );
        if (defaultTargetPlatform == TargetPlatform.macOS) {
          await persistCustomTlsCertificateAccess(
            certificatePath: certificatePath,
            privateKeyPath: privateKeyPath,
          );
        }
      } catch (e) {
        // Keep the saved paths and macOS bookmarks pointing at the same files.
        // The native bookmark method updates its bookmarks only after creating
        // both new bookmarks successfully, so a failed call leaves the old
        // bookmarks in place and rolling back the paths restores consistency.
        try {
          if (previousCertificatePath != null && previousPrivateKeyPath != null) {
            await persistence.setCustomTlsCertificatePaths(
              certificatePath: previousCertificatePath,
              privateKeyPath: previousPrivateKeyPath,
            );
          } else {
            await persistence.clearCustomTlsCertificatePaths();
          }
        } catch (_) {
          // Preserve the original failure below.
        }
        rethrow;
      }
      _configGeneration++;
      if (!mounted) {
        return;
      }
      setState(() => _customFingerprint = identity.certificateHash);
      context.showSnackBar(t.tlsCertificatePage.success);
    } catch (e) {
      if (mounted) {
        setState(() => _error = t.tlsCertificatePage.invalidError(error: e.humanErrorMessage));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<bool?> _showExpiredConfirm(int validUntilSeconds) {
    final date = DateTime.fromMillisecondsSinceEpoch(validUntilSeconds * 1000).toLocal();
    String twoDigits(int value) => value.toString().padLeft(2, '0');
    final validUntil = '${date.year}-${twoDigits(date.month)}-${twoDigits(date.day)} ${twoDigits(date.hour)}:${twoDigits(date.minute)}';
    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t.tlsCertificatePage.expiredConfirmTitle),
        content: Text(t.tlsCertificatePage.expiredConfirmContent(validUntil: validUntil)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(t.general.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(t.tlsCertificatePage.applyAnyway),
          ),
        ],
      ),
    );
  }

  Future<void> _reset() async {
    final persistence = context.read(persistenceProvider);
    setState(() => _busy = true);
    try {
      await persistence.clearCustomTlsCertificatePaths();
      _configGeneration++;
      if (mounted) {
        setState(() {
          _certificatePath = null;
          _privateKeyPath = null;
          _customFingerprint = null;
          _error = null;
        });
      }
      if (defaultTargetPlatform == TargetPlatform.macOS) {
        await removeCustomTlsCertificateAccess();
      }
      if (!mounted) {
        return;
      }
      context.showSnackBar(t.tlsCertificatePage.resetSuccess);
    } catch (e) {
      if (mounted) {
        setState(() => _error = t.tlsCertificatePage.resetError(error: e.humanErrorMessage));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final securityContext = context.watch(securityProvider);
    final persistence = context.read(persistenceProvider);
    final isCustom = persistence.hasCustomTlsCertificate();
    final theme = Theme.of(context);
    final fingerprint = isCustom ? _customFingerprint : securityContext.certificateHash;

    return Scaffold(
      appBar: AppBar(title: Text(t.tlsCertificatePage.title)),
      body: ResponsiveListView(
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 20),
        children: [
          Text(t.tlsCertificatePage.info),
          const SizedBox(height: 15),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber_rounded, color: theme.colorScheme.warning),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t.tlsCertificatePage.fingerprintWarningTitle,
                      style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.warning),
                    ),
                    const SizedBox(height: 4),
                    Text(t.tlsCertificatePage.fingerprintWarning),
                  ],
                ),
              ),
            ],
          ),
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
                  if (fingerprint != null) SelectableText(fingerprint),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          Card(
            child: ListTile(
              leading: const Icon(Icons.description_outlined),
              title: Text(t.tlsCertificatePage.certificateFile),
              subtitle: Text(_certificatePath ?? t.tlsCertificatePage.notSelected),
              onTap: _busy ? null : () => _pickFile(isCertificate: true),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.key_outlined),
              title: Text(t.tlsCertificatePage.privateKeyFile),
              subtitle: Text(_privateKeyPath ?? t.tlsCertificatePage.notSelected),
              onTap: _busy ? null : () => _pickFile(isCertificate: false),
            ),
          ),
          Card(
            child: SwitchListTile(
              title: Text(t.tlsCertificatePage.useCertificateHostnames),
              subtitle: Text(t.tlsCertificatePage.useCertificateHostnamesInfo),
              value: _useCertificateHostnames,
              onChanged: _busy
                  ? null
                  : (value) async {
                      await persistence.setCustomTlsUseCertificateHostnames(value);
                      if (!mounted) {
                        return;
                      }
                      setState(() => _useCertificateHostnames = value);
                    },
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
            onPressed: _busy || _certificatePath == null || _privateKeyPath == null ? null : _apply,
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
