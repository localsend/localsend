import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_isolates/src/task/upload/uploads_at_once.dart';

void main() {
  test('a receiver that names no number gets 4 files at once', () {
    expect(uploadsAtOnce(null), 4);
  });

  test('a receiver gets as many files at once as it names', () {
    expect(uploadsAtOnce(12), 12);
    expect(uploadsAtOnce(6), 6);
    expect(uploadsAtOnce(2), 2);
  });

  test('never more than 12 files at once, and at least one', () {
    expect(uploadsAtOnce(64), 12);
    expect(uploadsAtOnce(0), 1);
  });
}
