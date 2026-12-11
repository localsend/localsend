import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/model/state/send/send_session_state.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/session_status.dart';

SendSessionState _session(Device target) => SendSessionState(
  sessionId: 'session',
  remoteSessionId: null,
  background: true,
  status: SessionStatus.waiting,
  target: target,
  files: const {},
  hashedFileCount: 0,
  startTime: null,
  endTime: null,
  sendingTasks: null,
  errorMessage: null,
);

void main() {
  test('matches devices by fingerprint even when their route changes', () {
    final first = Device.empty.copyWith(ip: '127.0.0.1', port: 50001, fingerprint: 'first');
    final second = Device.empty.copyWith(ip: '127.0.0.1', port: 50002, fingerprint: 'second');
    final firstSession = _session(first);
    final secondSession = _session(second);
    final sessions = [firstSession, secondSession];

    expect(sessions.forDevice(second), same(secondSession));
    expect(sessions.forDevice(first.copyWith(ip: '192.168.1.5', port: 53317)), same(firstSession));
  });

  test('matches destinations without fingerprints by IP and port', () {
    final first = Device.empty.copyWith(ip: '192.168.1.5', port: 50001);
    final second = Device.empty.copyWith(ip: '192.168.1.5', port: 50002);
    final secondSession = _session(second);
    final sessions = [_session(first), secondSession, _session(Device.empty)];

    expect(sessions.forDevice(second), same(secondSession));
    expect(sessions.forDevice(second.copyWith(ip: '192.168.1.6')), isNull);
    expect(sessions.forDevice(Device.empty), isNull);
  });

  test('matches an anonymous signaling destination by its signaling ID', () {
    final first = Device.empty.copyWith(signalingId: 'first');
    final second = Device.empty.copyWith(signalingId: 'second');
    final secondSession = _session(second);

    expect([_session(first), secondSession].forDevice(second), same(secondSession));
  });

  test('retains a waiting session when discovery identifies its endpoint', () {
    final unidentified = Device.empty.copyWith(ip: '127.0.0.1', port: 50001);
    final identified = unidentified.copyWith(fingerprint: 'peer');
    final waiting = _session(unidentified);
    final exact = _session(identified.copyWith(ip: '192.168.1.5', port: 53317));
    final otherPeer = _session(unidentified.copyWith(fingerprint: 'other'));

    expect([otherPeer, waiting].forDevice(identified), same(waiting));
    expect([otherPeer].forDevice(identified), isNull);
    expect([waiting, exact].forDevice(identified), same(exact));
    expect([waiting].forDevice(identified.copyWith(port: 50002)), isNull);
  });
}
