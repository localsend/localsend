import 'package:localsend_isolates/model/device.dart';

enum SendTabMode {
  normal,
  connect,
}

class PeerLinkState {
  final SendTabMode mode;
  final Device? connectedDevice;
  final Device? connectingDevice;
  final bool clipboardSyncEnabled;
  final String? lastSyncStatus;

  const PeerLinkState({
    required this.mode,
    required this.connectedDevice,
    required this.connectingDevice,
    required this.clipboardSyncEnabled,
    required this.lastSyncStatus,
  });

  static const initial = PeerLinkState(
    mode: SendTabMode.normal,
    connectedDevice: null,
    connectingDevice: null,
    clipboardSyncEnabled: true,
    lastSyncStatus: null,
  );

  PeerLinkState copyWith({
    SendTabMode? mode,
    Device? connectedDevice,
    bool clearConnectedDevice = false,
    Device? connectingDevice,
    bool clearConnectingDevice = false,
    bool? clipboardSyncEnabled,
    String? lastSyncStatus,
    bool clearLastSyncStatus = false,
  }) {
    return PeerLinkState(
      mode: mode ?? this.mode,
      connectedDevice: clearConnectedDevice ? null : (connectedDevice ?? this.connectedDevice),
      connectingDevice: clearConnectingDevice ? null : (connectingDevice ?? this.connectingDevice),
      clipboardSyncEnabled: clipboardSyncEnabled ?? this.clipboardSyncEnabled,
      lastSyncStatus: clearLastSyncStatus ? null : (lastSyncStatus ?? this.lastSyncStatus),
    );
  }
}
