import 'package:localsend_isolates/model/stored_security_context.dart';
import 'package:localsend_isolates/rust/api/crypto.dart' as rust;

/// Generates a random [StoredSecurityContext].
Future<StoredSecurityContext> generateSecurityContext() async {
  final result = await rust.generateSecurityContext();
  return StoredSecurityContext(
    privateKey: result.privateKey,
    publicKey: result.publicKey,
    certificate: result.certificate,
    certificateHash: result.certificateHash,
  );
}

/// Validates a user-provided certificate and private key and builds the device
/// TLS identity from them.
///
/// The certificate may contain a chain, with the leaf certificate first. The
/// private key must be unencrypted PEM.
Future<StoredSecurityContext> securityContextFromCertificate({
  required String certificate,
  required String privateKey,
}) async {
  final result = await rust.securityContextFromCertificate(
    certificate: certificate,
    privateKey: privateKey,
  );
  return StoredSecurityContext(
    privateKey: result.privateKey,
    publicKey: result.publicKey,
    certificate: result.certificate,
    certificateHash: result.certificateHash,
  );
}

/// Returns the DNS names covered by the leaf certificate.
Future<List<String>> certificateDnsNames(String certificate) async {
  return rust.certificateDnsNames(certificate: certificate);
}

/// Returns the validity period of the leaf certificate.
Future<rust.CertificateValidity> certificateValidity(String certificate) async {
  return rust.certificateValidity(certificate: certificate);
}

/// Verifies a certificate with a public key.
/// Throws an exception if the certificate is invalid.
Future<void> verifyCertificate({
  required String cert,
  required String publicKey,
}) async {
  await rust.verifyCert(cert: cert, publicKey: publicKey);
}
