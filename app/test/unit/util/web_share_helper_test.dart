import 'package:localsend_app/util/web_share_helper.dart';
import 'package:test/test.dart';

void main() {
  const localIps = ['192.168.1.10', '10.0.0.2'];

  test('uses the certificate DNS names with HTTPS, a custom certificate and host-name mode', () {
    expect(
      selectWebShareHosts(
        encrypted: true,
        hasCustomCertificate: true,
        useCertificateHostnames: true,
        certificateDnsNames: const ['share.example.test'],
        localIps: localIps,
      ),
      const ['share.example.test'],
    );
  });

  test('keeps local IPs when certificate host-name mode is disabled', () {
    expect(
      selectWebShareHosts(
        encrypted: true,
        hasCustomCertificate: true,
        useCertificateHostnames: false,
        certificateDnsNames: const ['share.example.test'],
        localIps: localIps,
      ),
      localIps,
    );
  });

  test('ignores wildcard certificate names', () {
    expect(
      selectWebShareHosts(
        encrypted: true,
        hasCustomCertificate: true,
        useCertificateHostnames: true,
        certificateDnsNames: const ['*.example.test', ''],
        localIps: localIps,
      ),
      localIps,
    );
  });

  test('falls back to local IPs when there are no certificate DNS names', () {
    expect(
      selectWebShareHosts(
        encrypted: true,
        hasCustomCertificate: true,
        useCertificateHostnames: true,
        certificateDnsNames: const [],
        localIps: localIps,
      ),
      localIps,
    );
  });

  test('uses local IPs without encryption or without a custom certificate', () {
    for (final options in [
      (encrypted: false, hasCustomCertificate: true),
      (encrypted: true, hasCustomCertificate: false),
    ]) {
      expect(
        selectWebShareHosts(
          encrypted: options.encrypted,
          hasCustomCertificate: options.hasCustomCertificate,
          useCertificateHostnames: true,
          certificateDnsNames: const ['share.example.test'],
          localIps: localIps,
        ),
        localIps,
      );
    }
  });
}
