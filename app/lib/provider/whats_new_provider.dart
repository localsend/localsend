import 'package:localsend_app/model/changelog.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// The release the app was just updated to, announced by a banner in the receive tab.
/// Releases with a dedicated WhatsNewPage open that page instead.
/// It is null when there is nothing to announce or the banner has been dismissed.
final whatsNewBannerProvider = StateProvider<ChangelogRelease?>((ref) => null, debugLabel: 'whatsNewBannerProvider');
