import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/util/native/clipboard_helper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const nativeChannel = MethodChannel('main-delegate-channel');
  late List<MethodCall> nativeCalls;
  var nativeResult = true;
  Object? nativeError;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    nativeCalls = [];
    nativeResult = true;
    nativeError = null;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(nativeChannel, (call) async {
      nativeCalls.add(call);
      if (nativeError != null) {
        throw nativeError!;
      }
      if (call.method == 'copyImageToClipboard') {
        return nativeResult;
      }
      return null;
    });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(nativeChannel, null);
  });

  test('copies image on macOS when native returns true', () async {
    final result = await copyImageToClipboard('/tmp/sample.png');

    expect(result, isTrue);
    expect(nativeCalls.length, 1);
    expect(nativeCalls.first.method, 'copyImageToClipboard');
    expect(nativeCalls.first.arguments, '/tmp/sample.png');
  });

  test('returns false on macOS when native returns false', () async {
    nativeResult = false;

    final result = await copyImageToClipboard('/tmp/sample.png');

    expect(result, isFalse);
    expect(nativeCalls.length, 1);
  });

  test('does not invoke channel on non-macOS platforms', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;

    final result = await copyImageToClipboard('/tmp/sample.png');

    expect(result, isFalse);
    expect(nativeCalls, isEmpty);
  });

  test('does not invoke channel when filePath is empty', () async {
    final result = await copyImageToClipboard('');

    expect(result, isFalse);
    expect(nativeCalls, isEmpty);
  });

  test('catches PlatformException and returns false', () async {
    nativeError = PlatformException(code: 'COPY_FAILED');

    final result = await copyImageToClipboard('/tmp/sample.png');

    expect(result, isFalse);
    expect(nativeCalls.length, 1);
  });
}
