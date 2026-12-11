import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/util/native/transfer_wakelock.dart';

void main() {
  test(
    'finishing before the platform grants the wake lock still releases it',
    () async {
      final requested = Completer<void>();
      final granted = Completer<void>();
      final calls = <bool>[];
      final wakelock = TransferWakelock(
        toggle: ({required enable}) async {
          calls.add(enable);
          if (enable) {
            requested.complete();
            await granted.future;
          }
        },
      );
      final page = Object();

      final acquiring = wakelock.update(page, active: true);
      await requested.future;
      expect(identical(wakelock.update(page, active: true), acquiring), isTrue);
      final finished = wakelock.update(page, active: false);
      unawaited(wakelock.update(page, active: false));
      expect(calls, [true]);
      granted.complete();
      await finished;

      expect(calls, [true, false]);
    },
  );

  test(
    'holds one wake lock until the last active progress page finishes',
    () async {
      final calls = <bool>[];
      final wakelock = TransferWakelock(
        toggle: ({required enable}) async => calls.add(enable),
      );
      final first = Object();
      final second = Object();

      await wakelock.update(first, active: true);
      await wakelock.update(first, active: true);
      await wakelock.update(second, active: true);
      await wakelock.update(first, active: false);
      await wakelock.update(first, active: false);
      expect(calls, [true]);

      await wakelock.update(second, active: false);
      expect(calls, [true, false]);
    },
  );

  test('progress updates do not retry a failed release', () async {
    final calls = <bool>[];
    final wakelock = TransferWakelock(
      toggle: ({required enable}) async {
        calls.add(enable);
        if (calls.length == 2) {
          throw StateError('could not release the wake lock');
        }
      },
    );
    final page = Object();

    await wakelock.update(page, active: true);
    final released = wakelock.update(page, active: false);
    await released;
    expect(calls, [true, false]);

    for (var i = 0; i < 100; i++) {
      final repeated = wakelock.update(page, active: false);
      expect(identical(repeated, released), isTrue);
      await repeated;
    }
    expect(calls, [true, false]);
  });

  test('a new transfer reuses the wake lock when release failed', () async {
    final calls = <bool>[];
    final wakelock = TransferWakelock(
      toggle: ({required enable}) async {
        calls.add(enable);
        if (calls.length == 2) {
          throw StateError('could not release the wake lock');
        }
      },
    );
    final first = Object();
    final next = Object();

    await wakelock.update(first, active: true);
    await wakelock.update(first, active: false);
    await wakelock.update(next, active: true);
    expect(calls, [true, false]);

    await wakelock.update(next, active: false);
    expect(calls, [true, false, false]);
  });

  test('a failed acquire is retried only after the wanted state changes', () async {
    final calls = <bool>[];
    final wakelock = TransferWakelock(
      toggle: ({required enable}) async {
        calls.add(enable);
        if (calls.length == 1) {
          throw StateError('could not acquire the wake lock');
        }
      },
    );
    final first = Object();
    final next = Object();

    final acquiring = wakelock.update(first, active: true);
    await acquiring;
    expect(calls, [true]);

    for (var i = 0; i < 100; i++) {
      final repeated = wakelock.update(first, active: true);
      expect(identical(repeated, acquiring), isTrue);
      await repeated;
    }
    await wakelock.update(next, active: true);
    expect(calls, [true]);

    await wakelock.update(first, active: false);
    expect(calls, [true]);
    await wakelock.update(next, active: false);
    expect(calls, [true]);

    await wakelock.update(next, active: true);
    expect(calls, [true, true]);
    await wakelock.update(next, active: false);
    expect(calls, [true, true, false]);
  });
}
