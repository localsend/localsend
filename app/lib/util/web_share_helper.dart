/// Returns the host names to show on the "Share via link" page.
///
/// With a custom TLS certificate, encryption and host-name mode enabled, links
/// use the DNS names covered by the certificate so that browsers accept them
/// instead of warning about a name mismatch. When host-name mode is disabled,
/// links keep using the local IP addresses (only the certificate is replaced).
/// Wildcard entries cannot be used verbatim in a URL and are ignored; without
/// a usable certificate name, the local IP addresses are used.
List<String> selectWebShareHosts({
  required bool encrypted,
  required bool hasCustomCertificate,
  required bool useCertificateHostnames,
  required List<String> certificateDnsNames,
  required List<String> localIps,
}) {
  if (!encrypted || !hasCustomCertificate || !useCertificateHostnames) {
    return localIps;
  }

  final names = certificateDnsNames.where((name) => name.isNotEmpty && !name.contains('*')).toList();
  return names.isNotEmpty ? names : localIps;
}
