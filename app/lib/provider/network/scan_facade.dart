import 'dart:async';

import 'package:collection/collection.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/local_ip_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:refena_flutter/refena_flutter.dart';

class _PendingDiscoveryRestart {
  Future<void>? pending;
}

final _pendingDiscoveryRestartProvider = Provider((ref) => _PendingDiscoveryRestart());

/// Discovers devices in stages, cheapest first: multicast announcement and
/// favorite probes right away, http-based discovery on the subnets only when
/// nothing was confirmed within 1 second.
class StartSmartScan extends AsyncGlobalAction {
  /// Maximum number of interfaces to scan.
  /// If there are more interfaces, the first ones will be used or the user needs to select one.
  static const maxInterfaces = 3;

  @override
  Future<void> reduce() async {
    final restartTracker = ref.read(_pendingDiscoveryRestartProvider);
    final localIpNotifier = ref.notifier(localIpProvider);
    final prevIps = ref.read(localIpProvider).localIps;
    await ref.redux(localIpProvider).dispatchAsync(FetchLocalIpAction());
    final currentIps = ref.read(localIpProvider).localIps;
    if (!const ListEquality<String>().equals(prevIps, currentIps)) {
      localIpNotifier.markDiscoveryRestartNeeded();
    }

    while (true) {
      final pending = restartTracker.pending;
      if (pending != null) {
        await pending;
        continue;
      }
      if (!localIpNotifier.consumeDiscoveryRestartNeeded()) {
        break;
      }
      final done = Completer<void>();
      restartTracker.pending = done.future;
      try {
        final restartDone = ref.redux(parentIsolateProvider).dispatchTakeResult(IsolateDiscoveryRestartAction()).drain<void>();
        await Future.wait<void>([
          restartDone,
          ref.notifier(serverProvider).ensureRunning(),
        ]);
      } catch (_) {
        localIpNotifier.markDiscoveryRestartNeeded();
        rethrow;
      } finally {
        if (identical(restartTracker.pending, done.future)) {
          restartTracker.pending = null;
        }
        if (!done.isCompleted) {
          done.complete();
        }
      }
    }

    final latestIps = ref.read(localIpProvider).localIps;
    final favorites = ref.read(favoritesProvider);
    final settings = ref.read(settingsProvider);
    final networkInterfaces = latestIps.take(maxInterfaces).toList();

    await ref
        .redux(nearbyDevicesProvider)
        .dispatchAsync(
          StartStagedScan(
            favorites: favorites,
            interfaces: networkInterfaces,
            port: settings.port,
            https: settings.https,
            grace: const Duration(seconds: 1),
          ),
        );
  }
}

/// HTTP based discovery on a fixed set of subnets.
class StartLegacySubnetScan extends AsyncGlobalAction {
  final List<String> subnets;

  StartLegacySubnetScan({
    required this.subnets,
  });

  @override
  Future<void> reduce() async {
    final settings = ref.read(settingsProvider);
    final port = settings.port;
    final https = settings.https;

    // send announcement in parallel
    ref.redux(nearbyDevicesProvider).dispatch(StartMulticastScan());

    await Future.wait<void>([
      for (final subnet in subnets) ref.redux(nearbyDevicesProvider).dispatchAsync(StartLegacyScan(port: port, localIp: subnet, https: https)),
    ]);
  }
}
