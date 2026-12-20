/// Returns the host names to show on the "Share via link" page.
///
/// With a custom TLS certificate, encryption and host-name mode enabled, links
/// use the DNS names covered by the certificate so that browsers accept them
/// instead of warning about a name mismatch. When host-name mode is disabled,
/// links keep using the local IP addresses (only the certificate is replaced).
/// Wildcard entries and other invalid host names are ignored; without a usable
/// certificate name, the local IP addresses are used.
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

  final names = <String>[];
  final seen = <String>{};
  for (final name in certificateDnsNames) {
    if (isValidCertificateHostname(name) && seen.add(name.toLowerCase())) {
      names.add(name);
    }
  }
  return names.isNotEmpty ? names : localIps;
}

final _dnsLabelPattern = RegExp(r'^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$');

/// Whether [name] is a DNS host name that can be placed in a URL.
///
/// Rejects wildcard entries, whitespace, empty or overlong labels, and any
/// character that could change the meaning of the URL.
bool isValidCertificateHostname(String name) {
  if (name.isEmpty || name.length > 253) {
    return false;
  }
  return name.split('.').every(_dnsLabelPattern.hasMatch);
}
