import 'dart:convert';

import 'package:localsend_isolates/util/file_path_helper.dart';
import 'package:test/test.dart';

void main() {
  test('rename a file without an extension does not add a trailing dot', () {
    expect('README'.withFileNameKeepExtension('renamed'), 'renamed');
  });

  test('rename a file preserves its extension', () {
    expect('photo.jpg'.withFileNameKeepExtension('renamed'), 'renamed.jpg');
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

  test('folderName with counter appends counter without splitting on dots', () {
    expect('Folder'.withFolderCount(2), 'Folder (2)');
    expect('Folder (2)'.withFolderCount(3), 'Folder (3)');
    expect('v1.0'.withFolderCount(2), 'v1.0 (2)');
    expect('v1.0 (2)'.withFolderCount(3), 'v1.0 (3)');
    expect('my.folder.v1'.withFolderCount(2), 'my.folder.v1 (2)');
    expect('.hidden.dir'.withFolderCount(2), '.hidden.dir (2)');
  });

  test('folderName with counter stays within 255 UTF-8 bytes without splitting multi-byte chars', () {
    final longAscii = 'a' * 255;
    final renamedAscii2 = longAscii.withFolderCount(2);
    expect(utf8.encode(renamedAscii2).length, 255);
    expect(renamedAscii2, '${'a' * 251} (2)');

    final renamedAscii10 = renamedAscii2.withFolderCount(10);
    expect(utf8.encode(renamedAscii10).length, 255);
    expect(renamedAscii10, '${'a' * 250} (10)');

    final longCjk = '中' * 85; // 255 bytes
    final renamedCjk = longCjk.withFolderCount(2);
    expect(utf8.encode(renamedCjk).length, lessThanOrEqualTo(255));
    expect(renamedCjk, '${'中' * 83} (2)');
    expect(utf8.decode(utf8.encode(renamedCjk)), renamedCjk);

    final emojiWithAscii = '${'😀' * 63}x'; // 253 bytes
    final renamedEmoji = emojiWithAscii.withFolderCount(2);
    expect(utf8.encode(renamedEmoji).length, 252);
    expect(renamedEmoji, '${'😀' * 62} (2)');
    expect(utf8.decode(utf8.encode(renamedEmoji)), renamedEmoji);
  });
}
