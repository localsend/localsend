use anyhow::Context;
use rustls::pki_types::pem::PemObject;
use rustls::pki_types::{CertificateDer, PrivateKeyDer};
use std::io::Cursor;
use x509_parser::asn1_rs::FromDer;
use x509_parser::certificate::X509Certificate;
use x509_parser::extensions::GeneralName;
use x509_parser::pem::Pem;
use x509_parser::x509::SubjectPublicKeyInfo;

/// A device TLS identity: a certificate (chain), its matching private key and
/// the SHA-256 fingerprint of the leaf certificate, which identifies the device.
#[derive(Debug)]
pub struct SelfSignedCert {
    /// The private key, PEM-encoded.
    pub private_key_pem: String,
    /// The public key of the leaf certificate, PEM-encoded (SPKI).
    pub public_key_pem: String,
    /// The certificate (chain), PEM-encoded, with the leaf certificate first.
    pub certificate_pem: String,
    /// The SHA-256 fingerprint of the leaf certificate in DER format,
    /// encoded as uppercase hex (see [fingerprint_from_cert_der]).
    pub fingerprint: String,
}

/// Generates a new device identity, used for both the HTTP server and client
/// certificates.
///
/// - RSA-2048, matching the certificates the Flutter app has historically
///   generated in Dart.
/// - `CN=LocalSend User` and no SANs: peers identify each other purely by the
///   certificate fingerprint, so the name carries no information.
/// - The serial number is derived from the hash of the public key
///   (rcgen's default when no serial number is set).
/// - Validity is rcgen's default (1975 to 4096), so certificates do not expire
///   in practice and never need to be rotated for time reasons.
pub fn generate_self_signed() -> anyhow::Result<SelfSignedCert> {
    use rsa::pkcs8::{EncodePrivateKey, EncodePublicKey, LineEnding};

    let mut rng = rsa::rand_core::OsRng;
    let private_key = rsa::RsaPrivateKey::new(&mut rng, 2048)?;
    let private_key_pem = private_key.to_pkcs8_pem(LineEnding::LF)?;
    let public_key_pem = private_key
        .to_public_key()
        .to_public_key_pem(LineEnding::LF)?;

    let key_pair = rcgen::KeyPair::try_from(private_key.to_pkcs8_der()?.as_bytes())?;
    let mut params = rcgen::CertificateParams::default();
    params.distinguished_name = rcgen::DistinguishedName::new();
    params
        .distinguished_name
        .push(rcgen::DnType::CommonName, "LocalSend User");
    let certificate = params.self_signed(&key_pair)?;

    Ok(SelfSignedCert {
        private_key_pem: private_key_pem.to_string(),
        public_key_pem,
        certificate_pem: certificate.pem(),
        fingerprint: fingerprint_from_cert_der(certificate.der()),
    })
}

/// Builds a device TLS identity from a user-provided certificate and private key.
///
/// The certificate may be a PEM chain, with the leaf certificate first, followed
/// by intermediate certificates. The private key must be an unencrypted PEM
/// PKCS#8, PKCS#1 or SEC1 key.
///
/// LocalSend identifies a device by the SHA-256 fingerprint of its leaf
/// certificate, not by a CA chain, so the certificate does not have to be
/// self-signed. It must match the private key. Time validity is reported by
/// [`certificate_validity_from_pem`] and is not enforced here, so a caller can
/// ask the user before using an expired certificate.
pub fn from_certificate_and_private_key(
    certificate_pem: &str,
    private_key_pem: &str,
) -> anyhow::Result<SelfSignedCert> {
    let certs = CertificateDer::pem_slice_iter(certificate_pem.as_bytes())
        .collect::<Result<Vec<_>, _>>()
        .context("Could not parse the certificate PEM")?;
    let leaf = certs
        .first()
        .context("The certificate file contains no certificate")?;

    let (_, parsed) = X509Certificate::from_der(leaf.as_ref())
        .map_err(|e| anyhow::anyhow!("Could not parse the certificate: {e}"))?;
    let key = PrivateKeyDer::from_pem_slice(private_key_pem.as_bytes())
        .context("Could not parse the private key PEM")?;

    // Use the same rustls key loader as the server and client. Unlike rcgen,
    // it also accepts PKCS#1 ("BEGIN RSA PRIVATE KEY") and SEC1
    // ("BEGIN EC PRIVATE KEY") keys, which is what e.g. nginx downloads use.
    // This also checks that the key matches the leaf certificate.
    let provider = rustls::crypto::ring::default_provider();
    rustls::sign::CertifiedKey::from_der(certs.clone(), key, &provider).context(
        "Unsupported or invalid private key, or it does not match the first (leaf) certificate",
    )?;

    let public_key_pem = public_key_from_cert(parsed)?;
    Ok(SelfSignedCert {
        private_key_pem: private_key_pem.to_string(),
        public_key_pem,
        certificate_pem: certificate_pem.to_string(),
        fingerprint: fingerprint_from_cert_der(leaf.as_ref()),
    })
}

/// Time validity of the leaf certificate in `certificate_pem`.
#[derive(Debug, Clone)]
pub struct CertificateValidity {
    /// Start of the validity period, as a Unix timestamp in seconds.
    pub not_before: i64,
    /// End of the validity period, as a Unix timestamp in seconds.
    pub not_after: i64,
    /// Whether the certificate is currently within its validity period.
    pub valid_now: bool,
}

/// Returns the validity period of the leaf certificate in `certificate_pem`.
pub fn certificate_validity_from_pem(
    certificate_pem: &str,
) -> anyhow::Result<CertificateValidity> {
    let leaf = CertificateDer::pem_slice_iter(certificate_pem.as_bytes())
        .next()
        .context("The certificate file contains no certificate")??;
    let (_, parsed) = X509Certificate::from_der(leaf.as_ref())
        .map_err(|e| anyhow::anyhow!("Could not parse the certificate: {e}"))?;
    Ok(CertificateValidity {
        not_before: parsed.validity.not_before.timestamp(),
        not_after: parsed.validity.not_after.timestamp(),
        valid_now: parsed.validity.is_valid(),
    })
}

/// Returns the DNS names from the subject alternative name extension of the
/// leaf certificate in `certificate_pem`.
///
/// These are the host names a browser considers covered by the certificate.
/// Wildcard names are returned unchanged; callers that build a URL must decide
/// whether they can use a wildcard entry.
pub fn dns_names_from_certificate_pem(certificate_pem: &str) -> anyhow::Result<Vec<String>> {
    let leaf = CertificateDer::pem_slice_iter(certificate_pem.as_bytes())
        .next()
        .context("The certificate file contains no certificate")??;
    let (_, parsed) = X509Certificate::from_der(leaf.as_ref())
        .map_err(|e| anyhow::anyhow!("Could not parse the certificate: {e}"))?;

    let mut dns_names = Vec::new();
    if let Some(extension) = parsed.subject_alternative_name()? {
        for name in &extension.value.general_names {
            if let GeneralName::DNSName(name) = name {
                dns_names.push((*name).to_string());
            }
        }
    }
    Ok(dns_names)
}

pub fn verify_cert_from_pem(cert: String, public_key: Option<&str>) -> anyhow::Result<()> {
    let (cert_pem, _) = Pem::read(Cursor::new(cert.into_bytes()))?;
    let parsed_cert: X509Certificate = cert_pem.parse_x509()?;

    verify_cert_from_cert(parsed_cert, public_key)
}

pub fn verify_cert_from_der(cert: &[u8], public_key: Option<&str>) -> anyhow::Result<()> {
    let (_, parsed_cert) = X509Certificate::from_der(&cert)?;

    verify_cert_from_cert(parsed_cert, public_key)
}

/// Verifies if the certificate is valid
/// - according to the signature
/// - according to the time validity
/// - according to the public key (if provided)
fn verify_cert_from_cert(cert: X509Certificate, public_key: Option<&str>) -> anyhow::Result<()> {
    if !cert.validity.is_valid() {
        return Err(anyhow::anyhow!("Time validity error"));
    }

    if let Some(public_key) = public_key {
        let cert_public_key = cert.tbs_certificate.subject_pki.parsed()?;

        let (public_key_pem, _) = Pem::read(Cursor::new(public_key.as_bytes()))?;
        let (_, public_key_spki) = SubjectPublicKeyInfo::from_der(&public_key_pem.contents)?;
        let expected_public_key = public_key_spki.parsed()?;

        if cert_public_key != expected_public_key {
            // We catch public key mismatch separately from signature verification
            // so that we can better unit test the function
            return Err(anyhow::anyhow!("Public key mismatch"));
        }
    }

    cert.verify_signature(None)?;

    Ok(())
}

/// Computes the SHA-256 fingerprint of a certificate in DER format.
/// Encoded as uppercase hex, the format used for LocalSend fingerprints.
pub fn fingerprint_from_cert_der(cert: &[u8]) -> String {
    crate::crypto::hash::sha256(cert)
        .iter()
        .map(|byte| format!("{byte:02X}"))
        .collect()
}

/// Extracts the public key from the certificate which is in DER format.
/// Encodes the public key in PEM format.
pub fn public_key_from_cert_der(cert: &[u8]) -> anyhow::Result<String> {
    let (_, parsed_cert) = X509Certificate::from_der(&cert)?;
    public_key_from_cert(parsed_cert)
}

/// Extracts the public key from the certificate.
/// Encodes the public key in PEM format.
pub fn public_key_from_cert(cert: X509Certificate) -> anyhow::Result<String> {
    let cert_public_key = cert.tbs_certificate.subject_pki.raw;
    let public_key = pem::encode(&pem::Pem::new("PUBLIC KEY", cert_public_key.to_vec()));
    Ok(public_key)
}

#[cfg(test)]
mod tests {
    use super::*;

    static PUBLIC_KEY: &str = "-----BEGIN PUBLIC KEY-----
MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAi9uDMYRn63SZtEPGRogZ
Gdu5XXBAoQeMO60mycoinqLKDWyZdpMo+XWY3wYVhoAyxgzDOcPjIf+Uq1oEy/0K
4WwfpbK8SCy851qgYkfMCT9D9mFvXwWoULJCUHFF7f947ArDE1nmuK1nNx2RodN2
wJCXyzPjw0jn06bwGeg0EqfUC8wvW4FTZ6t1tErzmRqRdMUWuCJwsk1IMbDbFePh
iK5jecOBG0RVVWLuw+TkuX8TUgrpIktH2+qEM1KdLyAMnL71hx2wMvE+lDKFKK9p
37zXK8omjl+VgTC8ocjGeYDDsl43ZtW09V0pb7Vz2FM8b7BgM06kvJl48PIe5puY
bQIDAQAB
-----END PUBLIC KEY-----";

    static CERT: &str = "-----BEGIN CERTIFICATE-----
MIIDGTCCAgGgAwIBAgIBATANBgkqhkiG9w0BAQsFADBQMRcwFQYDVQQDEw5Mb2Nh
bFNlbmQgVXNlcjEJMAcGA1UEChMAMQkwBwYDVQQLEwAxCTAHBgNVBAcTADEJMAcG
A1UECBMAMQkwBwYDVQQGEwAwHhcNMjUwMjA5MDAwMzE0WhcNMzUwMjA3MDAwMzE0
WjBQMRcwFQYDVQQDEw5Mb2NhbFNlbmQgVXNlcjEJMAcGA1UEChMAMQkwBwYDVQQL
EwAxCTAHBgNVBAcTADEJMAcGA1UECBMAMQkwBwYDVQQGEwAwggEiMA0GCSqGSIb3
DQEBAQUAA4IBDwAwggEKAoIBAQCL24MxhGfrdJm0Q8ZGiBkZ27ldcEChB4w7rSbJ
yiKeosoNbJl2kyj5dZjfBhWGgDLGDMM5w+Mh/5SrWgTL/QrhbB+lsrxILLznWqBi
R8wJP0P2YW9fBahQskJQcUXt/3jsCsMTWea4rWc3HZGh03bAkJfLM+PDSOfTpvAZ
6DQSp9QLzC9bgVNnq3W0SvOZGpF0xRa4InCyTUgxsNsV4+GIrmN5w4EbRFVVYu7D
5OS5fxNSCukiS0fb6oQzUp0vIAycvvWHHbAy8T6UMoUor2nfvNcryiaOX5WBMLyh
yMZ5gMOyXjdm1bT1XSlvtXPYUzxvsGAzTqS8mXjw8h7mm5htAgMBAAEwDQYJKoZI
hvcNAQELBQADggEBABZ+I7D6wkeSrsi1NBLP2zoZ5oGh+INNcGTravfOQHs4Fbas
/CysaUYjsD3fmaDh4MxgWEqAmWnnBiojfpGX2SGuFqRBKyT9DgitBt0L7Ezg1k3h
bfSiFW4hXWp75grVO8xfML7ZcWMlhKrOsOMUGiy1qs3qsyJ3w7B2Tz78HhXGO5dd
jyPmZarhixKO92UpEvKGxjO0E/3UUNUzxKTAAgFfhKpuwHUgIijM/EppZtA8OcSh
fEztiV0xKfcPVx4d6dqRt/NMElK1Ivw2vUuxTymphZkkFOzht9m73/kyKaeFp8Ij
VRus1zGVD8IVpIdPMyz01WJyS7M0fWaHXKWo+Bo=
-----END CERTIFICATE-----";

    #[test]
    fn test_verify_cert() {
        assert_eq!(
            verify_cert_from_pem(CERT.to_string(), Some(PUBLIC_KEY)).map_err(|e| e.to_string()),
            Ok(())
        );

        let cert_invalid_signature = "-----BEGIN CERTIFICATE-----
MIIDGTCCAgGgAwIBAgIBATANBgkqhkiG9w0BAQsFADBQMRcwFQYDVQQDEw5Mb2Nh
bFNlbmQgVXNlcjEJMAcGA1UEChMAMQkwBwYDVQQLEwAxCTAHBgNVBAcTADEJMAcG
A1UECBMAMQkwBwYDVQQGEwAwHhcNMjUwMjA5MDAwMzE0WhcNMzUwMjA3MDAwMzE0
WjBQMRcwFQYDVQQDEw5Mb2NhbFNlbmQgVXNlcjEJMAcGA1UEChMAMQkwBwYDVQQL
EwAxCTAHBgNVBAcTADEJMAcGA1UECBMAMQkwBwYDVQQGEwAwggEiMA0GCSqGSIb3
DQEBAQUAA4IBDwAwggEKAoIBAQCL24MxhGfrdJm0Q8ZGiBkZ27ldcEChB4w7rSbJ
yiKeosoNbJl2kyj5dZjfBhWGgDLGDMM5w+Mh/5SrWgTL/QrhbB+lsrxILLznWqBi
R8wJP0P2YW9fBahQskJQcUXt/3jsCsMTWea4rWc3HZGh03bAkJfLM+PDSOfTpvAZ
6DQSp9QLzC9bgVNnq3W0SvOZGpF0xRa4InCyTUgxsNsV4+GIrmN5w4EbRFVVYu7D
5OS5fxNSCukiS0fb6oQzUp0vIAycvvWHHbAy8T6UMoUor2nfvNcryiaOX5WBMLyh
yMZ5gMOyXjdm1bT1XSlvtXPYUzxvsGAzTqS8mXjw8h7mm5htAgMBAAEwDQYJKoZI
hvcNAQELBQADggEBABZ+I7D6wkeSrsi1NBLP2zoZ5oGh+INNcGTravfOQHs4Fbas
/CysaUYjsD3fmaDh4MxgWEqAmWnnBiojfpGX2SGuFqRBKyT9DgitBt0L7Ezg1k3h
bfSiFW4hXWp75grVO8xfML7ZcWMlhKrOsOMUGiy1qs3qsyJ3w7B2Tz78HhXGO5dd
jyPmZarhixKO92UpEvKGxjO0E/3UUNUzxKTAAgFfhKpuwHUgIijM/EppZtA8OcSh
fEztiV0xKfcPVx4d6dqRt/NMElK1Ivw2vUuxTymphZkkFOzht9m73/kyKaeFp8Ij
VRus1zGVD8IVpIdPMyz01WJySwAAAAAAAAAAAAA=
-----END CERTIFICATE-----"
            .to_string();
        assert_eq!(
            verify_cert_from_pem(cert_invalid_signature, Some(PUBLIC_KEY))
                .map_err(|e| e.to_string()),
            Err("signature verification error".to_string())
        );

        let cert_invalid_public_key = "-----BEGIN CERTIFICATE-----
MIIDGTCCAgGgAwIBAgIBATANBgkqhkiG9w0BAQsFADBQMRcwFQYDVQQDEw5Mb2Nh
bFNlbmQgVXNlcjEJMAcGA1UEChMAMQkwBwYDVQQLEwAxCTAHBgNVBAcTADEJMAcG
A1UECBMAMQkwBwYDVQQGEwAwHhcNMjUwMjA5MDI1ODQxWhcNMzUwMjA3MDI1ODQx
WjBQMRcwFQYDVQQDEw5Mb2NhbFNlbmQgVXNlcjEJMAcGA1UEChMAMQkwBwYDVQQL
EwAxCTAHBgNVBAcTADEJMAcGA1UECBMAMQkwBwYDVQQGEwAwggEiMA0GCSqGSIb3
DQEBAQUAA4IBDwAwggEKAoIBAQCnrVjQQ0mAfBaucJd5rbZX9usLROwHDuXdczFq
XJhb8pPjEF18FoDHzobjz5JWq+GDkBmcg0k6+AeETGQEaJisZDBWH7NOjJahGGnQ
0okw1iVUoEpQ26ZSFkr3H5NNtGAa6EkS4xb0bsEDb3vs69zRvFyrVd6OEqmdsRy3
aU2AvAMoLthgY8bUZ/XyWpbA8euV3VjkRSHsju+DOQH4oj46ZITJ3M2/x5o/3jqJ
ILBhoLcu7UJJTHYqeBsPSTkMIGKLkYSUPOd/mSgwQB854wks4nf+hO4VWvKQFx9X
4gIjS7vJ6e9rQOn2NFfluPbRiijmWIiwUDUWz3UW2RS0b6gDAgMBAAEwDQYJKoZI
hvcNAQELBQADggEBAAO3rG2YcQqH8Z7jDX82q0nn/bglOWvTySv4EP3FNrVPZKfN
aR+oLo8WdAWulbxXDIOK7XLk1V9SxEJvVxOTp2EIgcoWqJANoWjp+5nNInE02eNX
G8euvPvh+p/1cTbHxhrZqtsSpkAx1AbbbcvT+5hUUDXSU7cMN+vFjUqkEVrBlj7S
vFbLDHP82ywisZrkOfNapxV67U4ENaEwJ4P4OERnqOOieJr0elv598cSDu+OSKmt
rFNYYHERELX36g4+KcWGN223Pg4Xl0bFYqV0xwRUThh0657t8cioXaOsjjpKnGAm
eVVihnrJ3sdk7nnreAYMse/OipyufRyZ9t3WU8A=
-----END CERTIFICATE-----"
            .to_string();
        assert_eq!(
            verify_cert_from_pem(cert_invalid_public_key, Some(PUBLIC_KEY))
                .map_err(|e| e.to_string()),
            Err("Public key mismatch".to_string())
        );

        let cert_expired = "-----BEGIN CERTIFICATE-----
MIIDGTCCAgGgAwIBAgIBATANBgkqhkiG9w0BAQsFADBQMRcwFQYDVQQDEw5Mb2Nh
bFNlbmQgVXNlcjEJMAcGA1UEChMAMQkwBwYDVQQLEwAxCTAHBgNVBAcTADEJMAcG
A1UECBMAMQkwBwYDVQQGEwAwHhcNMjUwMjA5MjEwOTQ0WhcNMjUwMjA5MjEwOTQ0
WjBQMRcwFQYDVQQDEw5Mb2NhbFNlbmQgVXNlcjEJMAcGA1UEChMAMQkwBwYDVQQL
EwAxCTAHBgNVBAcTADEJMAcGA1UECBMAMQkwBwYDVQQGEwAwggEiMA0GCSqGSIb3
DQEBAQUAA4IBDwAwggEKAoIBAQCL24MxhGfrdJm0Q8ZGiBkZ27ldcEChB4w7rSbJ
yiKeosoNbJl2kyj5dZjfBhWGgDLGDMM5w+Mh/5SrWgTL/QrhbB+lsrxILLznWqBi
R8wJP0P2YW9fBahQskJQcUXt/3jsCsMTWea4rWc3HZGh03bAkJfLM+PDSOfTpvAZ
6DQSp9QLzC9bgVNnq3W0SvOZGpF0xRa4InCyTUgxsNsV4+GIrmN5w4EbRFVVYu7D
5OS5fxNSCukiS0fb6oQzUp0vIAycvvWHHbAy8T6UMoUor2nfvNcryiaOX5WBMLyh
yMZ5gMOyXjdm1bT1XSlvtXPYUzxvsGAzTqS8mXjw8h7mm5htAgMBAAEwDQYJKoZI
hvcNAQELBQADggEBAH2/F6iEH8W5gIHcKJ6/EbrG2BY5Uhg5U8X6yPk6z9ctmY6w
n7fDT749PMVDJq+qhIcnoBlUgVJdJ2qFa5h3VaSF+tUFu/CImr+S8TYHCdQGYXA5
6b/pnHmbrWqZdNdxs6Y80A9Mu+iNeLDcrTo60/zGfJsiD9Cnlj0Q6c8nn+Obzeqq
iIwUmPFw0krH+ku/DlSenKnyL8jaktf48neufu0jObUvCuj62I2WlFZwzXd8CnDR
X2/mKq6FWHCDR6RTh1yMLfD+NoVNcswxwMFq8ILCfBuTjNVaSFm3eUqKeEOAaDes
nidU/qXQvBJ7NPUkXXgbcgqxK735iijOqQHmKts=
-----END CERTIFICATE-----"
            .to_string();
        assert_eq!(
            verify_cert_from_pem(cert_expired, Some(PUBLIC_KEY)).map_err(|e| e.to_string()),
            Err("Time validity error".to_string())
        );
    }

    #[test]
    fn test_generate_self_signed() {
        let generated = generate_self_signed().unwrap();

        assert!(generated
            .private_key_pem
            .starts_with("-----BEGIN PRIVATE KEY-----"));
        assert!(generated
            .public_key_pem
            .starts_with("-----BEGIN PUBLIC KEY-----"));

        // The certificate is self-consistent and carries the generated public key.
        verify_cert_from_pem(
            generated.certificate_pem.clone(),
            Some(&generated.public_key_pem),
        )
        .unwrap();

        // The fingerprint matches the DER bytes of the certificate.
        let (cert_pem, _) =
            Pem::read(Cursor::new(generated.certificate_pem.as_bytes().to_vec())).unwrap();
        assert_eq!(
            generated.fingerprint,
            fingerprint_from_cert_der(&cert_pem.contents)
        );

        // The public key extracted from the certificate is the generated one.
        let extracted = public_key_from_cert_der(&cert_pem.contents).unwrap();
        assert_eq!(
            extracted.replace("\r\n", "\n").trim(),
            generated.public_key_pem.trim()
        );
    }

    #[test]
    fn test_identity_from_ca_signed_certificate_chain() {
        let mut ca_params = rcgen::CertificateParams::new(Vec::<String>::new()).unwrap();
        ca_params.is_ca = rcgen::IsCa::Ca(rcgen::BasicConstraints::Unconstrained);
        let ca_key = rcgen::KeyPair::generate().unwrap();
        let ca_cert = ca_params.self_signed(&ca_key).unwrap();
        let issuer = rcgen::Issuer::new(ca_params, ca_key);

        let mut leaf_params =
            rcgen::CertificateParams::new(vec!["localsend.test".to_string()]).unwrap();
        leaf_params
            .distinguished_name
            .push(rcgen::DnType::CommonName, "localsend.test");
        let leaf_key = rcgen::KeyPair::generate().unwrap();
        let leaf_cert = leaf_params.signed_by(&leaf_key, &issuer).unwrap();

        let chain = format!("{}\n{}", leaf_cert.pem(), ca_cert.pem());
        let key_pem = leaf_key.serialize_pem();

        let loaded = from_certificate_and_private_key(&chain, &key_pem).unwrap();
        assert_eq!(loaded.certificate_pem, chain);
        assert_eq!(loaded.private_key_pem, key_pem);
        assert_eq!(
            loaded.fingerprint,
            fingerprint_from_cert_der(leaf_cert.der())
        );
        assert_eq!(
            dns_names_from_certificate_pem(&chain).unwrap(),
            vec!["localsend.test".to_string()]
        );
        assert_eq!(
            public_key_from_cert_der(leaf_cert.der()).unwrap(),
            loaded.public_key_pem
        );

        // LocalSend's device-to-device certificate check still accepts only
        // self-signed certificates. The CA-issued chain is only used for the
        // link-share server.
        assert!(verify_cert_from_pem(chain.clone(), Some(&loaded.public_key_pem)).is_err());

        // A private key that does not belong to the leaf certificate is rejected.
        let other_key = rcgen::KeyPair::generate().unwrap();
        let err = from_certificate_and_private_key(&chain, &other_key.serialize_pem()).unwrap_err();
        assert!(err.to_string().contains("does not match"), "{err}");
    }

    #[test]
    fn test_identity_from_pkcs1_rsa_private_key() {
        use rsa::pkcs1::EncodeRsaPrivateKey;
        use rsa::pkcs8::{DecodePrivateKey, LineEnding};

        let generated = generate_self_signed().unwrap();
        let key = rsa::RsaPrivateKey::from_pkcs8_pem(&generated.private_key_pem).unwrap();
        let pkcs1_pem = key.to_pkcs1_pem(LineEnding::LF).unwrap();
        assert!(pkcs1_pem.starts_with("-----BEGIN RSA PRIVATE KEY-----"));

        let loaded =
            from_certificate_and_private_key(&generated.certificate_pem, &pkcs1_pem).unwrap();
        assert_eq!(loaded.fingerprint, generated.fingerprint);
        assert_eq!(
            loaded.public_key_pem.replace("\r\n", "\n"),
            generated.public_key_pem
        );
    }

    #[test]
    fn test_certificate_validity_reports_expired() {
        let mut params = rcgen::CertificateParams::new(vec!["expired.test".to_string()]).unwrap();
        params.not_before = rcgen::date_time_ymd(2000, 1, 1);
        params.not_after = rcgen::date_time_ymd(2001, 1, 1);
        let key = rcgen::KeyPair::generate().unwrap();
        let cert = params.self_signed(&key).unwrap();

        let validity = certificate_validity_from_pem(&cert.pem()).unwrap();
        assert!(!validity.valid_now);
        assert!(validity.not_before < validity.not_after);

        // An expired certificate can still be loaded after explicit confirmation.
        let loaded =
            from_certificate_and_private_key(&cert.pem(), &key.serialize_pem()).unwrap();
        assert_eq!(
            loaded.fingerprint,
            fingerprint_from_cert_der(cert.der())
        );

        let generated = generate_self_signed().unwrap();
        let validity = certificate_validity_from_pem(&generated.certificate_pem).unwrap();
        assert!(validity.valid_now);
    }

    #[test]
    fn test_fingerprint_from_cert_der() {
        let (cert_pem, _) = Pem::read(Cursor::new(CERT.as_bytes().to_vec())).unwrap();
        assert_eq!(
            fingerprint_from_cert_der(&cert_pem.contents),
            // Must match the Dart side: uppercase hex SHA-256 of the DER bytes.
            "4BADDE53A7F7CDEEED93189FD898E02BF6B4806CA4C05DE0ACE08319B86552FA"
        );
    }
}
