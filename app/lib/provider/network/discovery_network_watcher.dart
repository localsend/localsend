import 'dart:async';

import 'package:collection/collection.dart';
import 'package:localsend_app/model/state/network_state.dart';
import 'package:localsend_app/provider/local_ip_provider.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:logging/logging.dart';
import 'package:refena_flutter/refena_flutter.dart';

final _logger = Logger('DiscoveryNetworkWatcher');

/// Restarts the discovery whenever the local IP addresses change.
///
/// The multicast sockets are bound to the interfaces that exist when the
/// discovery starts. Without a restart, this device stays invisible on every
/// network that comes up later, e.g. when the app is launched on login before
/// the network is ready.
StreamSubscription<void> restartDiscoveryOnNetworkChange(Ref ref) {
  return ref.stream(localIpProvider).listen((event) {
    if (!_localIpsChanged(event.prev, event.next)) {
      return;
    }

    _logger.info('Local IP addresses changed. Restarting discovery.');
    ref.redux(parentIsolateProvider).dispatch(IsolateDiscoveryRestartAction());
  });
}

bool _localIpsChanged(NetworkState prev, NetworkState next) {
  // The first result is not a change: the discovery starts at about the same time.
  // The order is irrelevant, it only reflects the ranking.
  return prev.initialized && !const SetEquality<String>().equals(prev.localIps.toSet(), next.localIps.toSet());
}
