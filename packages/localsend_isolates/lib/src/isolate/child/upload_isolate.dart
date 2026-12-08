import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/rust/api/cancel.dart';
import 'package:localsend_isolates/rust/api/http.dart';
import 'package:localsend_isolates/src/isolate/child/http_provider.dart';
import 'package:localsend_isolates/src/isolate/child/main.dart';
import 'package:localsend_isolates/src/isolate/dto/send_to_isolate_data.dart';
import 'package:localsend_isolates/src/task/upload/http_upload.dart';
import 'package:localsend_isolates/util/android_channel.dart';
import 'package:localsend_isolates/util/rust.dart';
import 'package:pool/pool.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:typed_isolates/typed_isolates.dart';

/// How many files of a [HttpUploadFilesTask] are uploaded in parallel.
const _concurrency = 2;

/// How often a single file is uploaded at most when the receiver keeps
/// rejecting it with a checksum mismatch (HTTP 422).
/// Must not exceed MAX_UPLOAD_ATTEMPTS of the Rust server which stops
/// accepting retries at some point.
const _maxUploadAttempts = 3;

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
/// isolate. Up to [_concurrency] files are uploaded in parallel and progress
/// is reported across the complete list.
class HttpUploadFilesTask implements BaseHttpUploadTask {
  final String? remoteSessionId;
  final List<HttpUploadFile> files;
  final Device device;

  HttpUploadFilesTask({
    required this.remoteSessionId,
    required this.files,
    required this.device,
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

class _UploadTaskCancellation {
  bool cancelled = false;
  final Set<RsCancellationToken> activeTokens = {};
  final Completer<void> _cancelledCompleter = Completer<void>();

  Future<void> get onCancel => _cancelledCompleter.future;

  RsCancellationToken createFileToken() {
    final token = createCancellationToken();
    activeTokens.add(token);
    if (cancelled) {
      token.cancel();
    }
    return token;
  }

  void releaseFileToken(RsCancellationToken token) {
    activeTokens.remove(token);
  }

  void cancelAll() {
    cancelled = true;
    if (!_cancelledCompleter.isCompleted) {
      _cancelledCompleter.complete();
    }
    for (final token in activeTokens.toList()) {
      token.cancel();
    }
    activeTokens.clear();
  }
}

Future<int> _openFileDescriptorForAttempt({
  required String uri,
  required _UploadTaskCancellation cancellation,
  required Duration timeout,
  required RsCancellationToken fileCancelToken,
}) {
  if (cancellation.cancelled) {
    throw StateError('Upload cancelled');
  }

  final completer = Completer<int>();
  Timer? timer;
  var abandoned = false;

  void abort(Object error) {
    if (!abandoned && !completer.isCompleted) {
      abandoned = true;
      timer?.cancel();
      completer.completeError(error);
    }
  }

  if (timeout > Duration.zero) {
    timer = Timer(timeout, () {
      fileCancelToken.cancel();
      abort(TimeoutException('Timed out opening file descriptor', timeout));
    });
  }

  unawaited(
    cancellation.onCancel.then((_) {
      abort(StateError('Upload cancelled'));
    }),
  );

  final openFuture = Future<int>.sync(() => getFileDescriptorAndroid(uri: uri));
  unawaited(
    openFuture.then(
      (fd) {
        timer?.cancel();
        if (abandoned || cancellation.cancelled) {
          unawaited(closeFileDescriptorAndroid(fileDescriptor: fd));
          abort(StateError('Upload cancelled'));
          return;
        }
        if (!completer.isCompleted) {
          completer.complete(fd);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        timer?.cancel();
        if (!abandoned && !completer.isCompleted) {
          abandoned = true;
          completer.completeError(error, stackTrace);
        }
      },
    ),
  );

  return completer.future;
}

/// Map of cancellation coordinators for each task.
/// Task ID -> [_UploadTaskCancellation]
final _cancelTokenProvider = Provider((ref) => <int, _UploadTaskCancellation>{});

@visibleForTesting
void cancelHttpUploadTask(Ref ref, int taskId) {
  final cancellation = ref.read(_cancelTokenProvider).remove(taskId);
  cancellation?.cancelAll();
}

@visibleForTesting
Future<void> runHttpUploadTask({
  required Ref ref,
  required int taskId,
  required HttpUploadFilesTask uploadTask,
  required void Function(IsolateTaskStreamResult<HttpUploadEvent>) sendToMain,
  Duration inactivityTimeout = defaultUploadInactivityTimeout,
}) async {
  // One client for the whole task: pinned to the receiver, so no file
  // content can be streamed to a different peer, and shared by all files
  // of the task so the connection is reused.
  final client = ref.read(httpProvider).pinnedTo(uploadTask.device.fingerprint);

  final cancellation = _UploadTaskCancellation();
  ref.read(_cancelTokenProvider).putIfAbsent(taskId, () => cancellation);
  var terminalSent = false;

  try {
    await Pool(_concurrency).forEach<HttpUploadFile, void>(uploadTask.files, (file) async {
      if (cancellation.cancelled || !ref.read(_cancelTokenProvider).containsKey(taskId)) {
        // the task was canceled, do not upload the remaining files
        return;
      }

      RsCancellationToken? fileCancelToken;
      try {
        sendToMain(
          IsolateTaskStreamResult.event(
            id: taskId,
            data: HttpUploadFileStartedEvent(fileId: file.fileId),
          ),
        );

        final filePath = file.filePath;
        final isContentUri = filePath?.startsWith('content://') ?? false;
        fileCancelToken = cancellation.createFileToken();
        if (cancellation.cancelled) {
          throw StateError('Upload cancelled');
        }

        for (var attempt = 1; ; attempt++) {
          // The file descriptor is consumed by the upload, so a fresh one
          // is needed for every attempt.
          final fileDescriptor = isContentUri
              ? await _openFileDescriptorForAttempt(
                  uri: filePath!,
                  cancellation: cancellation,
                  timeout: inactivityTimeout,
                  fileCancelToken: fileCancelToken,
                )
              : null;
          if (cancellation.cancelled) {
            if (fileDescriptor != null) {
              unawaited(closeFileDescriptorAndroid(fileDescriptor: fileDescriptor));
            }
            throw StateError('Upload cancelled');
          }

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
                        id: taskId,
                        data: HttpUploadFileProgressEvent(
                          fileId: file.fileId,
                          progress: progress,
                        ),
                      ),
                    );
                  },
                  cancelToken: fileCancelToken,
                  inactivityTimeout: inactivityTimeout,
                );
            break;
          } on RsHttpClientError_StatusCode catch (e) {
            if (e.status != 422 || attempt >= _maxUploadAttempts || cancellation.cancelled) {
              rethrow;
            }
            // The receiver discarded the file because its checksum did not
            // match (e.g. the file changed while being read). Send it again.
          }
        }

        sendToMain(
          IsolateTaskStreamResult.event(
            id: taskId,
            data: HttpUploadFileFinishedEvent(fileId: file.fileId),
          ),
        );
      } catch (e) {
        sendToMain(
          IsolateTaskStreamResult.event(
            id: taskId,
            data: HttpUploadFileFailedEvent(
              fileId: file.fileId,
              error: e.humanErrorMessage,
            ),
          ),
        );
      } finally {
        if (fileCancelToken != null) {
          cancellation.releaseFileToken(fileCancelToken);
        }
      }
    }).drain<void>();
  } catch (e) {
    terminalSent = true;
    sendToMain(
      IsolateTaskStreamResult.error(
        id: taskId,
        error: e.humanErrorMessage,
      ),
    );
  } finally {
    ref.read(_cancelTokenProvider).remove(taskId);
    if (!terminalSent) {
      sendToMain(
        IsolateTaskStreamResult.done(
          id: taskId,
        ),
      );
    }
  }
}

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
      switch (task.data) {
        case HttpUploadFilesTask uploadTask:
          await runHttpUploadTask(
            ref: ref,
            taskId: task.id,
            uploadTask: uploadTask,
            sendToMain: sendToMain,
          );
          return;
        case HttpUploadCancelTask cancelTask:
          cancelHttpUploadTask(ref, cancelTask.taskId);
          return;
      }
    },
  );
}
