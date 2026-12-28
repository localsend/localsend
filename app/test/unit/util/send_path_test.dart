import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/util/native/send_path.dart';
import 'package:path/path.dart' as p;

void main() {
  test('POSIX folder and file selections preserve literal backslashes', () {
    const file = r'/tmp/seasons/Spring\Summer.txt';
    expect(sendPath(file, context: p.posix), r'Spring\Summer.txt');
    expect(sendPath(file, from: '/tmp/seasons', context: p.posix), r'Spring\Summer.txt');
    expect(sendPath(file, from: '/tmp', context: p.posix), r'seasons/Spring\Summer.txt');
  });

  test('POSIX transfer names distinguish literal backslashes, underscores and subfolders', () {
    final names = [
      for (final file in [r'a\b.txt', 'a_b.txt', 'a/b.txt']) sendPath('/tmp/$file', from: '/tmp', context: p.posix),
    ];
    expect(names, [r'a\b.txt', 'a_b.txt', 'a/b.txt']);
  });

  test('Windows folder selections use forward slashes between components', () {
    const file = r'C:\seasons\Spring\Summer.txt';
    expect(sendPath(file, context: p.windows), 'Summer.txt');
    expect(sendPath(file, from: r'C:\seasons', context: p.windows), 'Spring/Summer.txt');
  });
}
