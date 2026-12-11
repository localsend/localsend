import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/util/native/channel/android_channel.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('org.localsend.localsend_app/localsend');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  void answerShareIntentReady(Future<Object?> Function() answer) {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'shareIntentReady');
      return answer();
    });
  }

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('flushPendingShareIntentsAndroid reports replayed share intents', () async {
    answerShareIntentReady(() async => true);
    expect(await flushPendingShareIntentsAndroid(), isTrue);
  });

  test('flushPendingShareIntentsAndroid reports no share intent when none was held back', () async {
    answerShareIntentReady(() async => false);
    expect(await flushPendingShareIntentsAndroid(), isFalse);
  });

  test('flushPendingShareIntentsAndroid reports no share intent when the call fails', () async {
    answerShareIntentReady(() async => throw PlatformException(code: 'error'));
    expect(await flushPendingShareIntentsAndroid(), isFalse);
  });
}
