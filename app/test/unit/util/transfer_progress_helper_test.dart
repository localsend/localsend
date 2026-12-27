import 'package:localsend_app/util/transfer_progress_helper.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:test/test.dart';

void main() {
  group('calculateOverallProgress', () {
    test('returns byte ratio when totalBytes is positive', () {
      expect(
        calculateOverallProgress(
          currBytes: 50,
          totalBytes: 200,
          status: SessionStatus.sending,
          finishedCount: 0,
          selectedFilesCount: 2,
        ),
        0.25,
      );
    });

    test('clamps byte ratio to [0, 1]', () {
      expect(
        calculateOverallProgress(
          currBytes: 250,
          totalBytes: 200,
          status: SessionStatus.finished,
          finishedCount: 1,
          selectedFilesCount: 1,
        ),
        1.0,
      );
    });

    test('returns 1.0 when totalBytes is 0 and session is finished', () {
      expect(
        calculateOverallProgress(
          currBytes: 0,
          totalBytes: 0,
          status: SessionStatus.finished,
          finishedCount: 3,
          selectedFilesCount: 3,
        ),
        1.0,
      );
    });

    test('returns 1.0 when totalBytes is 0 and session is finished even with empty selection', () {
      expect(
        calculateOverallProgress(
          currBytes: 0,
          totalBytes: 0,
          status: SessionStatus.finished,
          finishedCount: 0,
          selectedFilesCount: 0,
        ),
        1.0,
      );
    });

    test('returns finished file ratio while sending zero-byte files', () {
      expect(
        calculateOverallProgress(
          currBytes: 0,
          totalBytes: 0,
          status: SessionStatus.sending,
          finishedCount: 2,
          selectedFilesCount: 4,
        ),
        0.5,
      );
    });

    test('returns 0.0 when totalBytes is 0 and no files are finished or selected', () {
      expect(
        calculateOverallProgress(
          currBytes: 0,
          totalBytes: 0,
          status: SessionStatus.waiting,
          finishedCount: 0,
          selectedFilesCount: 0,
        ),
        0.0,
      );
    });

    test('returns partial ratio when finishedWithErrors on zero-byte files', () {
      expect(
        calculateOverallProgress(
          currBytes: 0,
          totalBytes: 0,
          status: SessionStatus.finishedWithErrors,
          finishedCount: 1,
          selectedFilesCount: 3,
        ),
        closeTo(1 / 3, 1e-9),
      );
    });
  });
}
