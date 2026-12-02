import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// Fingerprints of devices the user dismissed from the nearby device list.
/// Persisted so they stay hidden across restarts until the user restores them.
final hiddenDevicesProvider = ReduxProvider<HiddenDevicesService, Set<String>>((ref) {
  return HiddenDevicesService(ref.read(persistenceProvider));
});

class HiddenDevicesService extends ReduxNotifier<Set<String>> {
  final PersistenceService _persistence;

  HiddenDevicesService(this._persistence);

  @override
  Set<String> init() => _persistence.getHiddenDevices();
}

/// Hide a device: it is dropped from the current nearby list and ignored by
/// future discovery until [ClearHiddenDevicesAction] restores the list.
class HideDeviceAction extends AsyncReduxAction<HiddenDevicesService, Set<String>> {
  final String fingerprint;

  HideDeviceAction(this.fingerprint);

  @override
  Future<Set<String>> reduce() async {
    if (state.contains(fingerprint)) {
      return state;
    }
    final updated = Set<String>.unmodifiable({...state, fingerprint});
    await notifier._persistence.setHiddenDevices(updated);
    return updated;
  }
}

/// Restore all hidden devices so they can reappear on the next scan.
class ClearHiddenDevicesAction extends AsyncReduxAction<HiddenDevicesService, Set<String>> {
  @override
  Future<Set<String>> reduce() async {
    if (state.isEmpty) {
      return state;
    }
    await notifier._persistence.setHiddenDevices(const {});
    return const {};
  }
}
