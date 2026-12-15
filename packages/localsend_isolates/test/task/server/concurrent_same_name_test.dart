// Regression test: a sender uploads several files with the same name at the
// same time. Every file must be saved under its own path, otherwise the files
// overwrite each other and the receiver ends up with the same content twice.
//
// Loads the real Rust dylib and replicates the event loop of
// `server_isolate.dart` (including `prepareFileSaveTarget`) without isolates.
// Skipped when the dylib is missing; build it with
// `cargo build -p rust_lib_localsend_app` from the repo root.
@Timeout(Duration(minutes: 2))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_isolates/rust/api/server.dart';
import 'package:localsend_isolates/rust/frb_generated.dart';
import 'package:localsend_isolates/src/task/server/file_saver.dart';
import 'package:path/path.dart' as p;

const _port = 40902;

File? _findDylib() {
  final dir = '${Directory.current.path}/../../target/debug';
  for (final name in ['librust_lib_localsend_app.so', 'librust_lib_localsend_app.dylib', 'rust_lib_localsend_app.dll']) {
    final file = File('$dir/$name');
    if (file.existsSync()) {
      return file;
    }
  }
  return null;
}

void main() {
  test('concurrent uploads with the same file name do not overwrite each other', () async {
    final dylib = _findDylib();
    if (dylib == null) {
      markTestSkipped('Rust dylib not built (cargo build -p rust_lib_localsend_app)');
      return;
    }
    await RustLib.init(externalLibrary: ExternalLibrary.open(dylib.path));

    final tempDir = await Directory.systemTemp.createTemp('same_name_repro');
    final createdDirectories = <String>{};

    final server = await startServer(
      port: _port,
      tls: null,
      alias: 'Receiver',
      version: '2.2',
      deviceModel: 'Test',
      deviceType: null,
      fingerprint: 'RECEIVER-FINGERPRINT',
      pin: null,
      verifyChecksums: false,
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

    // Mirrors the event loop in server_isolate.dart: every upload is handled
    // concurrently, the save path is chosen via prepareFileSaveTarget.
    final eventLoop = () async {
      await for (final event in server.listen()) {
        switch (event) {
          case RsServerEvent_PrepareUpload(:final files):
            unawaited(server.respondPrepareUpload(acceptedFileIds: files.keys.toList()));
          case RsServerEvent_FileUpload(:final sessionId, :final fileId, :final file):
            unawaited(
              Future(() async {
                final target = await prepareFileSaveTarget(
                  destinationDirectory: tempDir.path,
                  cacheDirectory: tempDir.path,
                  fileName: file.fileName,
                  saveToGallery: false,
                  createdDirectories: createdDirectories,
                );
                await for (final _ in server.respondFileUpload(
                  sessionId: sessionId,
                  fileId: fileId,
                  path: target.path,
                  fileDescriptor: null,
                  fileSize: file.size,
                )) {}
              }),
            );
          default:
            break;
        }
      }
    }();

    final client = HttpClient();
    const fileCount = 8;
    const size = 256 * 1024;
    final fileIds = List.generate(fileCount, (i) => 'id-$i');

    final prepareReq = await client.postUrl(Uri.parse('http://127.0.0.1:$_port/api/localsend/v2/prepare-upload'));
    prepareReq.headers.contentType = ContentType.json;
    prepareReq.write(
      jsonEncode({
        'info': {
          'alias': 'Sender',
          'version': '2.2',
          'fingerprint': 'SENDER-FINGERPRINT',
          'port': 1,
          'protocol': 'http',
          'download': false,
        },
        'files': {
          for (final id in fileIds)
            id: {
              'id': id,
              'fileName': 'image.jpg', // same name for every file
              'size': size,
              'fileType': 'image/jpeg',
            },
        },
      }),
    );
    final prepareRes = await prepareReq.close();
    final prepareBody = jsonDecode(await utf8.decodeStream(prepareRes)) as Map<String, dynamic>;
    expect(prepareRes.statusCode, 200);
    final sessionId = prepareBody['sessionId'] as String;
    final tokens = (prepareBody['files'] as Map<String, dynamic>).cast<String, String>();

    // All files are uploaded at the same time; file i consists of byte i.
    Future<int> upload(int i) async {
      final id = fileIds[i];
      final req = await client.postUrl(
        Uri.parse('http://127.0.0.1:$_port/api/localsend/v2/upload?sessionId=$sessionId&fileId=$id&token=${tokens[id]}'),
      );
      req.headers.contentLength = size;
      req.add(List.filled(size, i));
      final res = await req.close();
      await res.drain<void>();
      return res.statusCode;
    }

    final statuses = await Future.wait([for (var i = 0; i < fileCount; i++) upload(i)]);
    expect(statuses, everyElement(200));

    final saved = tempDir.listSync().whereType<File>().toList();
    final contents = saved.map((f) => f.readAsBytesSync().first).toList()..sort();

    expect(
      saved.map((f) => p.basename(f.path)).toList()..sort(),
      hasLength(fileCount),
      reason: 'every file needs its own path',
    );
    expect(contents, List.generate(fileCount, (i) => i), reason: 'each file must keep its own content');

    client.close(force: true);
    await server.stop();
    unawaited(eventLoop);
    await tempDir.delete(recursive: true);
  });
}
