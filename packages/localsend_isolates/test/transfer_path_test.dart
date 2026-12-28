import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_isolates/src/task/server/file_saver.dart';
import 'package:path/path.dart' as p;

void main() {
  test('only forward slashes introduce folders in transfer names', () {
    for (final paths in [p.posix, p.windows]) {
      expect(splitTransferPath(r'seasons/Spring\Summer.txt', paths), ['seasons', r'Spring\Summer.txt']);
      expect(splitTransferPath('seasons/Spring/Summer.txt', paths), ['seasons', 'Spring', 'Summer.txt']);
    }
  });

  test('Windows still rejects parent references and rooted paths before sanitizing', () {
    for (final name in [r'..\report.txt', r'dir\..\report.txt', '../report.txt', r'C:\report.txt', r'\\host\share\report.txt', '/report.txt']) {
      expect(() => splitTransferPath(name, p.windows), throwsA('Path traversal detected'));
    }
  });
}
