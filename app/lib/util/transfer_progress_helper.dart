import 'package:localsend_isolates/model/session_status.dart';

/// Computes the overall transfer progress in `[0, 1]`.
///
/// When [totalBytes] is zero (e.g. a transfer consisting only of empty files),
/// byte ratios are undefined, so progress falls back to [SessionStatus.finished]
/// (`1.0`) or the fraction of completed files.
double calculateOverallProgress({
  required int currBytes,
  required int totalBytes,
  required SessionStatus status,
  required int finishedCount,
  required int selectedFilesCount,
}) {
  if (totalBytes > 0) {
    return (currBytes / totalBytes).clamp(0.0, 1.0);
  }
  if (status == SessionStatus.finished) {
    return 1.0;
  }
  if (selectedFilesCount > 0) {
    return (finishedCount / selectedFilesCount).clamp(0.0, 1.0);
  }
  return 0.0;
}
