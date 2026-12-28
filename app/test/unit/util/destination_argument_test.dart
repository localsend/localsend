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

    test('Should ignore values of other flags', () {
      expect(parseDestinationArgument(['--text', '--destination=/a']), null);
      expect(parseDestinationArgument(['-t', '--destination=/a']), null);
      expect(parseDestinationArgument(['--share', '--destination=/a']), null);
      expect(parseDestinationArgument(['--destination=/a', '--text', '--destination=/b']), '/a');
      expect(parseDestinationArgument(['--text', 'message', '--destination=/a']), '/a');
    });

    test('Should ignore values of consecutive flags', () {
      // Like in `LoadSelectionFromArgsAction`, the first value belongs to `--share` and the second one to `--text`.
      expect(parseDestinationArgument(['--share', '--text', '{}', '--destination=/a']), null);
      expect(parseDestinationArgument(['-t', '--share', '{}', '--destination=/a']), null);
      expect(parseDestinationArgument(['--share', '--text', '{}', 'message', '--destination=/a']), '/a');
      expect(parseDestinationArgument(['--text', '-t', 'message', '--destination=/a']), '/a');
    });

    test('Should keep whitespace of the folder name', () {
      expect(parseDestinationArgument(['--destination=/tmp/inbox ']), '/tmp/inbox ');
    }, skip: Platform.isWindows ? 'Windows ignores trailing spaces' : false);

    test('Should only remove trailing spaces on Windows', () {
      expect(parseDestinationArgument(['--destination=  inbox  ']), '  inbox');
      expect(parseDestinationArgument(['--destination=  ']), null);
      // Other whitespace belongs to the folder name.
      expect(parseDestinationArgument(['--destination=C:\\inbox\u3000']), 'C:\\inbox\u3000');
      expect(parseDestinationArgument(['--destination=C:\\inbox\u00a0 ']), 'C:\\inbox\u00a0');
    }, testOn: 'windows');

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

    test('Should keep leading whitespace of a relative folder', () {
      expect(resolveDestinationArguments(['--destination=  sub']), ['--destination=${p.join(Directory.current.path, '  sub')}']);
    });

    test('Should not change the value of a text flag', () {
      expect(resolveDestinationArguments(['--text', '--destination=.']), ['--text', '--destination=.']);
    });

    test('Should remove the current folder from the path', () {
      expect(resolveDestinationArguments(['--destination=.']), ['--destination=${Directory.current.path}']);
    });

    test('Should follow links before going to the parent folder', () {
      final root = Directory(Directory.systemTemp.createTempSync().resolveSymbolicLinksSync());
      addTearDown(() => root.deleteSync(recursive: true));
      Directory('${root.path}/inbox').createSync();
      Directory('${root.path}/elsewhere/inbox').createSync(recursive: true);
      Directory('${root.path}/elsewhere/child').createSync();
      Link('${root.path}/link').createSync('${root.path}/elsewhere/child');

      expect(
        resolveDestinationArguments(['--destination=${root.path}/link/../inbox']),
        ['--destination=${root.path}/elsewhere/inbox'],
      );
    }, skip: Platform.isWindows ? 'Windows removes ".." without following links' : false);

    test('Should keep an empty flag', () {
      expect(resolveDestinationArguments(['--destination=']), ['--destination=']);
    });
  });
}
