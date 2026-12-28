import 'dart:async';

import 'package:collection/collection.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:localsend_app/model/state/network_state.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:localsend_isolates/util/network_interfaces.dart';
import 'package:logging/logging.dart';
import 'package:network_info_plus/network_info_plus.dart' as plugin;
import 'package:refena_flutter/refena_flutter.dart';

final _logger = Logger('NetworkInfo');

final localIpProvider = ReduxProvider<LocalIpService, NetworkState>((ref) {
  return LocalIpService(
    ref.notifier(settingsProvider),
  );
});

StreamSubscription? _subscription;

class LocalIpService extends ReduxNotifier<NetworkState> {
  final SettingsService _settingsService;
  bool _discoveryRestartNeeded = false;

  LocalIpService(this._settingsService);

  void markDiscoveryRestartNeeded() {
    _discoveryRestartNeeded = true;
  }

  bool consumeDiscoveryRestartNeeded() {
    final needed = _discoveryRestartNeeded;
    _discoveryRestartNeeded = false;
    return needed;
  }

  @override
  NetworkState init() {
    return const NetworkState(
      localIps: [],
      initialized: false,
    );
  }

  @override
  get initialAction => InitLocalIpAction();
}

/// Fetches the local IP address and registers a listener to update the IP address
class InitLocalIpAction extends ReduxAction<LocalIpService, NetworkState> {
  @override
  NetworkState reduce() {
    if (!kIsWeb) {
      // ignore: discarded_futures
      _subscription?.cancel();

      if (checkPlatform([TargetPlatform.windows])) {
        // https://github.com/localsend/localsend/issues/12
        // https://github.com/localsend/localsend/issues/78
      } else {
        _subscription = Connectivity().onConnectivityChanged.listen((_) async {
          await dispatchAsync(FetchLocalIpAction());
        });
      }
    }

    return state;
  }

  @override
  void after() {
    // ignore: discarded_futures
    dispatchAsync(FetchLocalIpAction());
  }
}

class FetchLocalIpAction extends AsyncReduxAction<LocalIpService, NetworkState> {
  @override
  Future<NetworkState> reduce() async {
    final nextIps = await _getIp(
      whitelist: notifier._settingsService.state.networkWhitelist,
      blacklist: notifier._settingsService.state.networkBlacklist,
    );
    if (state.initialized && !const ListEquality<String>().equals(state.localIps, nextIps)) {
      notifier.markDiscoveryRestartNeeded();
    }
    return NetworkState(
      localIps: nextIps,
      initialized: true,
    );
  }
}

Future<List<String>> _getIp({
  required List<String>? whitelist,
  required List<String>? blacklist,
}) async {
  final info = plugin.NetworkInfo();
  String? ip;
  try {
    ip = await info.getWifiIP();
  } catch (e) {
    _logger.warning('Failed to get wifi IP', e);
  }

  final interfaces = await getNetworkInterfaces(
    whitelist: whitelist,
    blacklist: blacklist,
  );
  final virtualIps = <String>{};
  final nativeResult = <String>[];
  for (final interface in interfaces) {
    final isVirtual = isVirtualInterfaceName(interface.name);
    for (final addr in interface.addresses) {
      if (addr.address.contains(':')) {
        continue;
      }
      nativeResult.add(addr.address);
      if (isVirtual) {
        virtualIps.add(addr.address);
      }
    }
  }

  final addresses = rankIpAddresses(nativeResult, ip, virtualIps: virtualIps);
  _logger.info('Network state: $addresses');
  return addresses;
}

List<String> rankIpAddresses(
  List<String> nativeResult,
  String? thirdPartyResult, {
  Set<String> virtualIps = const {},
}) {
  if (thirdPartyResult == null) {
    return nativeResult._rankIpAddresses(null, virtualIps);
  } else if (nativeResult.isEmpty) {
    return [thirdPartyResult];
  } else if (thirdPartyResult.endsWith('.1')) {
    return {thirdPartyResult, ...nativeResult}.toList()._rankIpAddresses(null, virtualIps);
  } else {
    return {thirdPartyResult, ...nativeResult}.toList()._rankIpAddresses(thirdPartyResult, virtualIps);
  }
}

extension ListIpExt on List<String> {
  List<String> _rankIpAddresses(String? primary, Set<String> virtualIps) {
    int score(String ip) {
      if (ip == primary) {
        return 10;
      }
      if (virtualIps.contains(ip)) {
        return ip.endsWith('.1') ? -2 : -1;
      }
      return ip.endsWith('.1') ? 0 : 1;
    }

    return sorted((a, b) => score(b).compareTo(score(a)));
  }
}
