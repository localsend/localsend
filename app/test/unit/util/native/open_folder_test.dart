import 'package:localsend_app/util/native/open_folder.dart';
import 'package:test/test.dart';

void main() {
  group('explorerSelectArguments', () {
    test('adds a trailing space to paths without one, so that they get quoted', () {
      expect(explorerSelectArguments(r'C:\Downloads\report,final.pdf'), ['/select,', 'C:\\Downloads\\report,final.pdf ']);
      expect(explorerSelectArguments(r'C:\Downloads\x=y.txt'), ['/select,', 'C:\\Downloads\\x=y.txt ']);
      expect(explorerSelectArguments(r'C:\a,b\plain.txt'), ['/select,', 'C:\\a,b\\plain.txt ']);
    });

    test('keeps paths that contain a space, which are quoted already', () {
      expect(explorerSelectArguments(r'C:\Downloads\report, final.pdf'), ['/select,', r'C:\Downloads\report, final.pdf']);
    });
  });
}
