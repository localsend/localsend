import 'dart:io';

import 'package:localsend_app/util/destination_argument.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('parseDestinationArgument', () {
    test('Should return null without the flag', () {
      expect(parseDestinationArgument([]), null);
      expect(parseDestinationArgument(['--hidden', 'file.txt']), null);
    });

    test('Should return null for an empty folder', () {
      expect(parseDestinationArgument(['--destination=']), null);
    });

    test('Should keep spaces and equal signs', () {
      expect(parseDestinationArgument(['--hidden', '--destination=/my files/a=b']), '/my files/a=b');
    });

    test('Should use the last flag', () {
      expect(parseDestinationArgument(['--destination=/a', '--destination=/b']), '/b');
    });

    test('Should restore the backslash of a quoted drive root', () {
      expect(parseDestinationArgument(['--destination=C:"']), r'C:\');
    }, testOn: 'windows');
  });

  group('resolveDestinationArguments', () {
    test('Should make a relative folder absolute and keep other arguments', () {
      expect(
        resolveDestinationArguments(['--hidden', '--destination=sub', 'file.txt']),
        ['--hidden', '--destination=${p.join(Directory.current.path, 'sub')}', 'file.txt'],
      );
    });

    test('Should keep an empty flag', () {
      expect(resolveDestinationArguments(['--destination=']), ['--destination=']);
    });
  });
}
