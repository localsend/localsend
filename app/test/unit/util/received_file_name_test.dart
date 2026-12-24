import 'package:localsend_app/util/received_file_name.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('keeps relative folders without exposing the destination directory', () {
    final path = p.join('downloads', 'folder', 'photo (2).JPG');
    expect(receivedFileName('folder/photo.JPG', path), 'folder/photo (2).JPG');
    expect(receivedFileName(r'folder\photo.JPG', path), r'folder\photo (2).JPG');
  });

  test('keeps the requested name without a filesystem path', () {
    for (final path in [null, '', 'content://provider/document/123']) {
      expect(receivedFileName('photo.JPG', path), 'photo.JPG');
    }
  });
}
