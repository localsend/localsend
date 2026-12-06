import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/util/native/channel/android_channel.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:logging/logging.dart';
import 'package:refena_flutter/refena_flutter.dart';

final wifiAwareProvider = NotifierProvider<WifiAwareService, WifiAwareState>((ref) => WifiAwareService());

enum WifiAwareState {
  unsupported,
  off,
  changing,
  waiting,
  ready,
  unavailable
  ;

  bool get enabled => this == waiting || this == ready || this == unavailable;
}

class WifiAwareService extends Notifier<WifiAwareState> {
  static const _channel = MethodChannel('org.localsend/wifi_aware');
  static final _logger = Logger('WifiAware');

  int? _port;
  WifiAwareState _nativeStatus = WifiAwareState.waiting;
  Set<HttpChannel> _endpoints = const {};

  Set<HttpChannel> get endpoints => _endpoints;

  @override
  WifiAwareState init() {
    if (Platform.isAndroid || Platform.isIOS) {
      unawaited(_initialize());
    }
    return WifiAwareState.unsupported;
  }

  Future<void> _initialize() async {
    try {
      if (await _channel.invokeMethod<bool>('supported') != true) {
        return;
      }
      // A hot restart can leave a native session running without a Dart owner.
      await _channel.invokeMethod<void>('stop');
      _channel.setMethodCallHandler(_handleCall);
      ref.stream(serverProvider).listen((event) {
        if (_port != null && (event.next?.port != _port || event.next?.https != true)) {
          unawaited(disable());
        }
      });
      state = WifiAwareState.off;
    } catch (error) {
      _logger.fine('Wi-Fi Aware unavailable', error);
    }
  }

  Future<void> _handleCall(MethodCall call) async {
    if (_port == null) {
      return;
    }

    if (call.method == 'status') {
      _nativeStatus = switch (call.arguments) {
        'ready' => WifiAwareState.ready,
        'unavailable' => WifiAwareState.unavailable,
        _ => WifiAwareState.waiting,
      };
      if (state.enabled) {
        state = _nativeStatus;
      }
    } else if (call.method == 'endpoints') {
      final arguments = call.arguments;
      if (arguments is! List) {
        return;
      }
      final ports = arguments.whereType<int>().where((port) => port > 0 && port <= 65535);
      _setEndpoints({
        for (final port in ports) HttpChannel(host: '127.0.0.1', port: port, https: true),
      });
    }
  }

  void _setEndpoints(Set<HttpChannel> endpoints) {
    _endpoints = Set.unmodifiable(endpoints);
    ref.redux(parentIsolateProvider).dispatch(IsolateDiscoveryEndpointsAction(_endpoints));
  }

  Future<bool> enable() async {
    if (state != WifiAwareState.off) {
      return false;
    }
    state = WifiAwareState.changing;
    try {
      if (Platform.isAndroid && !await requestLocalNetworkPermissionAndroid()) {
        return false;
      }
      if (await _channel.invokeMethod<bool>('requestAccess') != true) {
        return false;
      }
      final server = ref.read(serverProvider);
      if (server == null || !server.https || server.port == 0 || (Platform.isAndroid && !server.ipv6Bound)) {
        return false;
      }
      _nativeStatus = WifiAwareState.waiting;
      _port = server.port;
      if (await _channel.invokeMethod<bool>('start', {'port': server.port}) != true || _port == null) {
        _port = null;
        return false;
      }
      state = _nativeStatus;
      return true;
    } catch (error) {
      _port = null;
      _logger.warning('Could not start Wi-Fi Aware', error);
      return false;
    } finally {
      if (state == WifiAwareState.changing && _port == null) {
        state = WifiAwareState.off;
      }
    }
  }

  Future<void> disable() async {
    if (_port == null) {
      return;
    }
    _port = null;
    state = WifiAwareState.changing;
    _setEndpoints({});
    try {
      await _channel.invokeMethod<void>('stop');
    } catch (error) {
      _logger.warning('Could not stop Wi-Fi Aware', error);
    } finally {
      state = WifiAwareState.off;
    }
  }

  static Future<bool> shouldSkipInboundRegistration(String host, String? ingressInterface) async {
    if (Platform.isIOS) {
      // The receiving bridge dials the local Rust server. Its source address
      // cannot be used to reach the sender.
      return host == '127.0.0.1';
    }
    final percent = host.indexOf('%');
    if (!Platform.isAndroid || percent == -1) {
      return false;
    }
    if (ingressInterface == null) {
      // A scoped connection whose interface disappeared before it could be
      // identified cannot supply a reliable route back to the peer.
      return true;
    }
    final scope = int.tryParse(host.substring(percent + 1));
    if (scope == null) {
      return true;
    }
    try {
      return await _channel.invokeMethod<bool>('shouldSkipScopedRegistration', {'interface': ingressInterface, 'scope': scope}) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> pair() async {
    try {
      return await _channel.invokeMethod<bool>('pair', {
            'title': t.wifiAware.title,
            'instructions': t.wifiAware.pairingInstructions,
            'publish': t.wifiAware.publish,
            'subscribe': t.wifiAware.subscribe,
            'unavailable': t.wifiAware.startFailed,
            'done': t.general.done,
          }) ??
          false;
    } catch (error) {
      _logger.warning('Could not open Wi-Fi Aware pairing', error);
      return false;
    }
  }
}
