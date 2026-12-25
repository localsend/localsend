import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show AnyhowException;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_isolates/rust/api/server.dart';
import 'package:localsend_isolates/rust/frb_generated.dart';

void main() {
  test('the HTTP server preserves leading U+FEFF in message previews across the Rust bridge', () async {
    final library = [
      for (final name in ['librust_lib_localsend_app.so', 'librust_lib_localsend_app.dylib', 'rust_lib_localsend_app.dll'])
        File('${Directory.current.path}/../../target/debug/$name'),
    ].where((file) => file.existsSync()).firstOrNull;
    if (library == null) {
      const reason = 'Run cargo build -p rust_lib_localsend_app first';
      if (Platform.environment['CI'] == 'true') {
        fail(reason);
      }
      markTestSkipped(reason);
      return;
    }
    await RustLib.init(externalLibrary: ExternalLibrary.open(library.path));
    final (server, port) = await _startReceiver();
    addTearDown(server.stop);
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final events = StreamIterator(server.listen().where((event) => event is RsServerEvent_PrepareUpload));
    addTearDown(events.cancel);

    for (final text in ['plain', 'a\uFEFFb', '\uFEFFLabel 32\n', '\uFEFF\uFEFF', '\uFEFF\u0000👋']) {
      final request = await client.postUrl(Uri.parse('http://127.0.0.1:$port/api/localsend/v2/prepare-upload'));
      request.headers.contentType = ContentType.json;
      request.add(
        utf8.encode(
          jsonEncode({
            'info': {'alias': 'Sender', 'version': '2.2', 'fingerprint': 'sender', 'port': 1, 'protocol': 'http', 'download': false},
            'files': {
              'note': {'id': 'note', 'fileName': 'note.txt', 'size': utf8.encode(text).length, 'fileType': 'text/plain', 'preview': text},
            },
          }),
        ),
      );
      final response = request.close();
      expect(await events.moveNext().timeout(const Duration(seconds: 5)), isTrue);
      final event = events.current as RsServerEvent_PrepareUpload;
      await server.respondPrepareUpload();
      await (await response).drain<void>();
      expect(event.files['note']!.preview, text);
    }
  });
}

Future<(RsHttpServer, int)> _startReceiver() async {
  // The bridge does not expose the port selected by Rust when passed zero.
  // Retry only address collisions between releasing the probe and binding.
  for (var attempt = 1; ; attempt++) {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    try {
      final server = await startServer(
        port: port,
        tls: null,
        alias: 'Receiver',
        version: '2.2',
        deviceModel: 'Test',
        deviceType: null,
        fingerprint: 'RECEIVER-FINGERPRINT',
        pin: null,
        verifyChecksums: true,
        web: const WebParams(
          mode: WebMode.disabled(),
          i18N: WebI18n(
            waiting: '',
            enterPin: '',
            invalidPin: '',
            tooManyAttempts: '',
            rejected: '',
            uploadRejected: '',
            busy: '',
            files: '',
            fileName: '',
            size: '',
            dropHint: '',
          ),
          pages: WebPages(),
        ),
        showToken: null,
      );
      return (server, port);
    } on AnyhowException catch (error) {
      if (attempt >= 3 || !RegExp(r'os error (48|98|10048)\b').hasMatch(error.message)) {
        rethrow;
      }
    }
  }
}
