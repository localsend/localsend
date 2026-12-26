import 'package:flutter/foundation.dart';
import 'package:localsend_app/util/native/directories.dart';
import 'package:test/test.dart';

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('keeps backslashes on Linux', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    expect(normalizeDirectoryPath(r'/home/me/Folder\B'), r'/home/me/Folder\B');
  });

  test('converts backslashes on Windows', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    expect(normalizeDirectoryPath(r'C:\Users\me'), 'C:/Users/me');
  });
}
