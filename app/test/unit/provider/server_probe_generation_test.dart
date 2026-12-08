import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/model/state/server/server_state.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';

ServerState _state(int port) {
  return ServerState(
    alias: 'Test',
    port: port,
    https: false,
    session: null,
    web: null,
  );
}

void main() {
  test('ensureRunning restarts server when both probes fail for the same listener generation', () async {
    final probedPorts = <int>[];
    final restartedPorts = <int>[];

    final service = ServerService(
      probeConnection: (port) async {
        probedPorts.add(port);
        throw Exception('connection refused');
      },
      probeDelay: (_) async {},
      onRestartDeadServer: (current) async {
        restartedPorts.add(current.port);
      },
    );

    final testProvider = NotifierProvider<ServerService, ServerState?>((ref) => service);
    final container = RefenaContainer();
    container.read(testProvider);
    service.replaceListenerForTest(_state(53317));

    await service.ensureRunning();

    expect(probedPorts, [53317, 53317]);
    expect(restartedPorts, [53317]);
  });

  test('ensureRunning cancels stale retry and does not restart replacement server during delay', () async {
    final probedPorts = <int>[];
    final restartedPorts = <int>[];
    final delayGate = Completer<void>();

    final service = ServerService(
      probeConnection: (port) async {
        probedPorts.add(port);
        throw Exception('connection refused');
      },
      probeDelay: (_) => delayGate.future,
      onRestartDeadServer: (current) async {
        restartedPorts.add(current.port);
      },
    );

    final testProvider = NotifierProvider<ServerService, ServerState?>((ref) => service);
    final container = RefenaContainer();
    container.read(testProvider);
    service.replaceListenerForTest(_state(53317));

    final probeFuture = service.ensureRunning();
    await Future<void>.delayed(Duration.zero);
    expect(probedPorts, [53317]);

    service.replaceListenerForTest(_state(53318));
    delayGate.complete();
    await probeFuture;

    expect(probedPorts, [53317]);
    expect(restartedPorts, isEmpty);
  });

  test('ensureRunning discards stale second-attempt failure when listener changes mid-probe', () async {
    final probedPorts = <int>[];
    final restartedPorts = <int>[];
    final secondAttemptGate = Completer<void>();

    final service = ServerService(
      probeConnection: (port) async {
        probedPorts.add(port);
        if (probedPorts.length == 2) {
          await secondAttemptGate.future;
        }
        throw Exception('connection refused');
      },
      probeDelay: (_) async {},
      onRestartDeadServer: (current) async {
        restartedPorts.add(current.port);
      },
    );

    final testProvider = NotifierProvider<ServerService, ServerState?>((ref) => service);
    final container = RefenaContainer();
    container.read(testProvider);
    service.replaceListenerForTest(_state(53317));

    final probeFuture = service.ensureRunning();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(probedPorts, [53317, 53317]);

    service.replaceListenerForTest(_state(53318));
    secondAttemptGate.complete();
    await probeFuture;

    expect(restartedPorts, isEmpty);
  });

  test('ensureRunning does not restart when second probe succeeds', () async {
    var attempts = 0;
    final restartedPorts = <int>[];

    final service = ServerService(
      probeConnection: (port) async {
        attempts++;
        if (attempts == 1) {
          throw Exception('transient failure');
        }
      },
      probeDelay: (_) async {},
      onRestartDeadServer: (current) async {
        restartedPorts.add(current.port);
      },
    );

    final testProvider = NotifierProvider<ServerService, ServerState?>((ref) => service);
    final container = RefenaContainer();
    container.read(testProvider);
    service.replaceListenerForTest(_state(53317));

    await service.ensureRunning();

    expect(attempts, 2);
    expect(restartedPorts, isEmpty);
  });
}
