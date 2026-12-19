import 'dart:io';

import 'package:localsend_app/util/security_helper.dart';
import 'package:localsend_isolates/model/stored_security_context.dart';

/// Reads the configured certificate chain and private key from disk and
/// validates that they belong together.
///
/// Only the link-share server uses this identity. The file contents are never
/// persisted; only the paths are.
Future<StoredSecurityContext> readCustomTlsIdentity({
  required String certificatePath,
  required String privateKeyPath,
}) async {
  final certificate = await File(certificatePath).readAsString();
  final privateKey = await File(privateKeyPath).readAsString();
  return securityContextFromCertificate(certificate: certificate, privateKey: privateKey);
}

/// Reads the DNS names covered by the configured certificate file.
Future<List<String>> readCertificateDnsNames(String certificatePath) async {
  final certificate = await File(certificatePath).readAsString();
  return certificateDnsNames(certificate);
}
