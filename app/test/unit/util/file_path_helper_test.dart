import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/util/file_path_helper.dart';
import 'package:test/test.dart';

void main() {
  test('rename a file without an extension does not add a trailing dot', () {
    expect('README'.withFileNameKeepExtension('renamed'), 'renamed');
  });

  test('rename a file preserves its extension', () {
    expect('photo.jpg'.withFileNameKeepExtension('renamed'), 'renamed.jpg');
  });

  test('rename ignores dots in parent directory names', () {
    expect('edition.v3/README'.withFileNameKeepExtension('part-1'), 'part-1');
    expect(r'edition.v4\README'.withFileNameKeepExtension('leaf'), 'leaf');
  });

  test('rename ignores the leading dot of an extensionless hidden file', () {
    expect('.badge'.withFileNameKeepExtension('badge'), 'badge');
    expect('edition.v3/.badge'.withFileNameKeepExtension('badge'), 'badge');
  });

  test('rename keeps a real extension', () {
    expect('edition.v3/photo.JPG'.withFileNameKeepExtension('renamed'), 'renamed.jpg');
    expect('.config.JSON'.withFileNameKeepExtension('renamed'), 'renamed.json');
  });

  test('guessFileType uses only the filename extension', () {
    expect('edition.v3/Photo.JPG'.guessFileType(), FileType.image);
    expect('edition.jpg/README'.guessFileType(), FileType.other);
    expect('.pdf'.guessFileType(), FileType.other);
  });

  test('fileName with counter', () async {
    expect('myFile'.withCount(1), 'myFile (1)');
    expect('myFile (1)'.withCount(2), 'myFile (2)');
  });

  test('fileName with counter keeps the extension', () {
    expect('photo.jpg'.withCount(2), 'photo (2).jpg');
    expect('photo (1).jpg'.withCount(3), 'photo (3).jpg');
  });

  test('fileName with counter keeps the case of the extension', () {
    expect('Photo.JPG'.withCount(2), 'Photo (2).JPG');
  });

  test('fileName with counter treats a leading dot as part of the name', () {
    expect('.bashrc'.withCount(2), '.bashrc (2)');
    expect('.config.json'.withCount(2), '.config (2).json');
  });
}
