import 'package:flutter/services.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/rust/api/cancel.dart';
import 'package:localsend_isolates/rust/api/http.dart';
import 'package:localsend_isolates/src/isolate/child/http_provider.dart';
import 'package:localsend_isolates/src/isolate/child/main.dart';
import 'package:localsend_isolates/src/isolate/dto/send_to_isolate_data.dart';
import 'package:localsend_isolates/src/task/upload/http_upload.dart';
import 'package:localsend_isolates/src/task/upload/uploads_at_once.dart';
import 'package:localsend_isolates/util/android_channel.dart';
import 'package:localsend_isolates/util/rust.dart';
import 'package:logging/logging.dart';
import 'package:pool/pool.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:typed_isolates/typed_isolates.dart';

final _logger = Logger('HttpUploadIsolate');

/// How often a single file is uploaded at most when the receiver keeps
/// rejecting it with a checksum mismatch (HTTP 422).
/// Must not exceed MAX_UPLOAD_ATTEMPTS of the Rust server which stops
/// accepting retries at some point.
const _maxUploadAttempts = 3;

/// How often the connection of a single file may break before the receiver
/// answers until the file counts as failed. The receiver does not count
/// these attempts: it has not seen the file.
const _maxBrokenConnections = 3;

sealed class BaseHttpUploadTask {}

class HttpUploadFile {
  final String remoteFileToken;
  final String fileId;
  final String? filePath;
  final List<int>? fileBytes;
  final int fileSize;

  HttpUploadFile({
    required this.remoteFileToken,
    required this.fileId,
    required this.filePath,
    required this.fileBytes,
    required this.fileSize,
  });
}

/// Uploads a list of files as one isolate task.
///
/// This task is intended to replace the file scheduling loop in the parent
/// isolate. Several files are uploaded in parallel ([uploadsAtOnce]) and
/// progress is reported across the complete list.
class HttpUploadFilesTask implements BaseHttpUploadTask {
  final String? remoteSessionId;
  final List<HttpUploadFile> files;
  final Device device;

  /// How many parallel uploads the receiver named in its answer to the upload
  /// request, `null` if it named none.
  final int? parallelUploads;

  HttpUploadFilesTask({
    required this.remoteSessionId,
    required this.files,
    required this.device,
    this.parallelUploads,
  });
}

class HttpUploadCancelTask implements BaseHttpUploadTask {
  final int taskId;

  HttpUploadCancelTask({required this.taskId});
}

/// A message sent from the upload isolate to the main isolate
/// reporting the state of a single file of a [HttpUploadFilesTask].
sealed class HttpUploadEvent {
  final String fileId;

  HttpUploadEvent({required this.fileId});
}

/// The upload of the file has started.
class HttpUploadFileStartedEvent extends HttpUploadEvent {
  HttpUploadFileStartedEvent({required super.fileId});
}

/// The upload progress of the file in the range [0, 1].
class HttpUploadFileProgressEvent extends HttpUploadEvent {
  final double progress;

  HttpUploadFileProgressEvent({
    required super.fileId,
    required this.progress,
  });
}

/// The file has been uploaded successfully.
class HttpUploadFileFinishedEvent extends HttpUploadEvent {
  HttpUploadFileFinishedEvent({required super.fileId});
}

/// The upload of the file has failed. The next file is still uploaded.
class HttpUploadFileFailedEvent extends HttpUploadEvent {
  final String error;

  HttpUploadFileFailedEvent({
    required super.fileId,
    required this.error,
  });
}

/// Map of cancel tokens for each task.
/// Task ID -> CancelToken
final _cancelTokenProvider = Provider((ref) => <int, RsCancellationToken>{});

Future<void> setupHttpUploadIsolate(
  Stream<SendToIsolateData<IsolateTask<BaseHttpUploadTask>>> receiveFromMain,
  void Function(IsolateTaskStreamResult<HttpUploadEvent>) sendToMain,
  InitialData initialData,
) async {
  await setupChildIsolateHelper(
    debugLabel: 'HttpUploadIsolate',
    receiveFromMain: receiveFromMain,
    sendToMain: sendToMain,
    initialData: initialData,
    init: (ref) async {
      // Initialize the platform method channel so getFileDescriptorAndroid
      // (used to resolve "content://" files) works inside this isolate.
      BackgroundIsolateBinaryMessenger.ensureInitialized(
        ref.read(syncProvider).rootIsolateToken as RootIsolateToken,
      );
    },
    handler: (ref, task) async {
      final HttpUploadFilesTask uploadTask;
      switch (task.data) {
        case HttpUploadFilesTask task:
          uploadTask = task;
          break;
        case HttpUploadCancelTask task:
          final cancelToken = ref.read(_cancelTokenProvider)[task.taskId];
          cancelToken?.cancel();
          ref.read(_cancelTokenProvider).remove(task.taskId);
          return;
      }

      // The clients of the task, each pinned to the receiver, so no file
      // content can be streamed to a different peer. A client keeps its
      // connection open, so the next file reuses it.
      //
      // Every upload that runs at the same time has a client of its own, so
      // the task opens as many connections as it uploads files at once. One
      // client for all of them opens many more: while an upload waits for a
      // new connection, a connection that another upload has finished on is
      // handed to it, the new connection is still set up and kept, and the
      // upload that finished sets up another one for its next file. A
      // receiver accepts only a few connections from one device.
      final clients = <RsHttpClient>[];
      final idleClients = <RsHttpClient>[];

      // Whether a file is sent again after its connection broke. Not while
      // the receiver cannot be reached at all (from a file that used up its
      // attempts until the receiver answers again): every attempt then waits
      // for the connection timeout, for each of the remaining files.
      var resendAfterBrokenConnection = true;

      final cancelToken = createCancellationToken();
      ref.read(_cancelTokenProvider).putIfAbsent(task.id, () => cancelToken);
      try {
        await Pool(uploadsAtOnce(uploadTask.parallelUploads)).forEach<HttpUploadFile, void>(uploadTask.files, (file) async {
          if (!ref.read(_cancelTokenProvider).containsKey(task.id)) {
            // the task was canceled, do not upload the remaining files
            return;
          }

          sendToMain(
            IsolateTaskStreamResult.event(
              id: task.id,
              data: HttpUploadFileStartedEvent(fileId: file.fileId),
            ),
          );

          final RsHttpClient client;
          if (idleClients.isNotEmpty) {
            client = idleClients.removeLast();
          } else {
            client = ref.read(httpProvider).pinnedTo(uploadTask.device.fingerprint);
            clients.add(client);
          }

          try {
            final filePath = file.filePath;
            final isContentUri = filePath?.startsWith('content://') ?? false;

            RsHttpClientError_Unreachable? brokenConnection;
            var brokenConnections = 0;
            for (var attempt = 1; ; attempt++) {
              // The file descriptor is consumed by the upload, so a fresh one
              // is needed for every attempt.
              final fileDescriptor = isContentUri ? await getFileDescriptorAndroid(uri: filePath!) : null;

              try {
                await ref
                    .read(httpUploadProvider)
                    .upload(
                      client: client,
                      stream: filePath == null && file.fileBytes != null ? Stream.value(file.fileBytes!) : null,
                      path: !isContentUri ? filePath : null,
                      fileDescriptor: fileDescriptor,
                      contentLength: file.fileSize,
                      target: uploadTask.device,
                      remoteSessionId: uploadTask.remoteSessionId,
                      fileId: file.fileId,
                      token: file.remoteFileToken,
                      onSendProgress: (progress) {
                        sendToMain(
                          IsolateTaskStreamResult.event(
                            id: task.id,
                            data: HttpUploadFileProgressEvent(
                              fileId: file.fileId,
                              progress: progress,
                            ),
                          ),
                        );
                      },
                      cancelToken: cancelToken,
                    );
                resendAfterBrokenConnection = true;
                break;
              } on RsHttpClientError_StatusCode catch (e) {
                resendAfterBrokenConnection = true;
                if (e.status == 403 && brokenConnection != null) {
                  // The receiver had started the file when the connection
                  // broke, so it does not take it again.
                  throw brokenConnection;
                }
                if (e.status != 422 || attempt - brokenConnections >= _maxUploadAttempts) {
                  rethrow;
                }
                // The receiver discarded the file because its checksum did not
                // match (e.g. the file changed while being read). Send it again.
              } on RsHttpClientError_Unreachable catch (e) {
                brokenConnections++;
                if (!resendAfterBrokenConnection || brokenConnections >= _maxBrokenConnections) {
                  resendAfterBrokenConnection = false;
                  rethrow;
                }
                // The connection broke before the receiver answered. A receiver
                // closes a connection that waits for its next request when the
                // sender has too many, which can hit a connection this upload
                // has just started on: the receiver has not seen the file then
                // and takes it when it is sent again.
                _logger.info('Sending file ${file.fileId} again: its connection broke before the receiver answered');
                brokenConnection = e;
                // Gives the receiver a moment, e.g. to free a connection.
                await Future<void>.delayed(Duration(milliseconds: 200 * brokenConnections));
                if (!ref.read(_cancelTokenProvider).containsKey(task.id)) {
                  // The task was canceled meanwhile.
                  rethrow;
                }
              }
            }

            sendToMain(
              IsolateTaskStreamResult.event(
                id: task.id,
                data: HttpUploadFileFinishedEvent(fileId: file.fileId),
              ),
            );
          } catch (e) {
            sendToMain(
              IsolateTaskStreamResult.event(
                id: task.id,
                data: HttpUploadFileFailedEvent(
                  fileId: file.fileId,
                  error: e.humanErrorMessage,
                ),
              ),
            );
          } finally {
            idleClients.add(client);
          }
        }).drain<void>();

        sendToMain(
          IsolateTaskStreamResult.done(
            id: task.id,
          ),
        );
      } finally {
        ref.read(_cancelTokenProvider).remove(task.id);
        // Closes the connections to the receiver. Without this they stay open
        // until the garbage collector frees the clients, and the receiver
        // counts them against the connections it accepts from this device.
        for (final client in clients) {
          client.dispose();
        }
      }
    },
  );
}
