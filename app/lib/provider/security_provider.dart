import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/util/security_helper.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/stored_security_context.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// This provider manages the [StoredSecurityContext].
/// It contains all the security related data for HTTPS communication.
final securityProvider = ReduxProvider<SecurityService, StoredSecurityContext>(
  (ref) {
    return SecurityService(ref.read(persistenceProvider));
  },
  onChanged: (_, next, ref) {
    ref.redux(parentIsolateProvider).dispatch(IsolateSyncSecurityContextAction(securityContext: next));
  },
);

class SecurityService extends ReduxNotifier<StoredSecurityContext> {
  final PersistenceService _persistence;

  SecurityService(this._persistence);

  @override
  StoredSecurityContext init() {
    return _persistence.getSecurityContext();
  }
}

/// Generates a new [StoredSecurityContext] and persists it.
///
/// This also removes a configured custom TLS certificate, so the device gets a
/// fresh generated identity.
class ResetSecurityContextAction extends AsyncReduxAction<SecurityService, StoredSecurityContext> {
  @override
  Future<StoredSecurityContext> reduce() async {
    final securityContext = await generateSecurityContext();
    await notifier._persistence.clearCustomSecurityContext();
    await notifier._persistence.setSecurityContext(securityContext);
    return securityContext;
  }
}

/// Validates and saves a user-provided TLS certificate and private key.
///
/// The certificate becomes the device's TLS identity for both HTTPS server and
/// client connections. Its leaf certificate fingerprint is the device
/// fingerprint from now on.
class ApplyCustomTlsCertificateAction extends AsyncReduxAction<SecurityService, StoredSecurityContext> {
  final String certificate;
  final String privateKey;

  ApplyCustomTlsCertificateAction({
    required this.certificate,
    required this.privateKey,
  });

  @override
  Future<StoredSecurityContext> reduce() async {
    final securityContext = await securityContextFromCertificate(
      certificate: certificate,
      privateKey: privateKey,
    );
    await notifier._persistence.setCustomSecurityContext(securityContext);
    return securityContext;
  }
}

/// Removes the custom TLS certificate and returns to the generated self-signed
/// device identity.
class UseDefaultTlsCertificateAction extends AsyncReduxAction<SecurityService, StoredSecurityContext> {
  @override
  Future<StoredSecurityContext> reduce() async {
    await notifier._persistence.clearCustomSecurityContext();
    return notifier._persistence.getDefaultSecurityContext();
  }
}
