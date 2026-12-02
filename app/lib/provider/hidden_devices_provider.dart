import 'dart:async';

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

  /// Serializes mutations to the hidden set.
  ///
  /// refena does not queue async actions on the same notifier, so a second
  /// mutation dispatched while the first persistence write is still pending
  /// would build on the same stale [state] snapshot and overwrite the first
  /// commit when it returns. Each mutation awaits the previous one here and
  /// only completes its own future in [ReduxAction.after], which the refena
  /// dispatcher calls after the new state has been committed.
  Future<void>? _pendingMutation;
}

/// Hide a device: it is dropped from the current nearby list and ignored by
/// future discovery until [ClearHiddenDevicesAction] restores the list.
class HideDeviceAction extends AsyncReduxAction<HiddenDevicesService, Set<String>> {
  final String fingerprint;

  HideDeviceAction(this.fingerprint);

  Completer<void>? _done;

  @override
  Future<Set<String>> reduce() async {
    final previous = notifier._pendingMutation;
    _done = Completer<void>();
    notifier._pendingMutation = _done!.future;
    if (previous != null) {
      // Wait until the previous mutation has committed, so [state] reflects it.
      await previous;
    }
    if (state.contains(fingerprint)) {
      return state;
    }
    final updated = Set<String>.unmodifiable({...state, fingerprint});
    await notifier._persistence.setHiddenDevices(updated);
    return updated;
  }

  @override
  void after() {
    _done?.complete();
  }
}

/// Restore all hidden devices so they can reappear on the next scan.
class ClearHiddenDevicesAction extends AsyncReduxAction<HiddenDevicesService, Set<String>> {
  Completer<void>? _done;

  @override
  Future<Set<String>> reduce() async {
    final previous = notifier._pendingMutation;
    _done = Completer<void>();
    notifier._pendingMutation = _done!.future;
    if (previous != null) {
      await previous;
    }
    if (state.isEmpty) {
      return state;
    }
    await notifier._persistence.setHiddenDevices(const {});
    return const {};
  }

  @override
  void after() {
    _done?.complete();
  }
}
