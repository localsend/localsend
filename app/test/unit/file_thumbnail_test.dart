import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/widget/file_thumbnail.dart';
import 'package:localsend_isolates/model/file_type.dart';

void main() {
  testWidgets('reselecting the same path gets a fresh thumbnail while rebuilds reuse it', (tester) async {
    CrossFile selection() => CrossFile(
      name: 'tile.png',
      fileType: FileType.image,
      size: 99,
      thumbnail: null,
      asset: null,
      path: '/tmp/tile.png',
      bytes: null,
      lastModified: null,
      lastAccessed: null,
    );

    Future<Object> cacheKey(Widget thumbnail) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(inputDecorationTheme: const InputDecorationTheme(fillColor: Colors.white)),
          home: thumbnail,
        ),
      );
      return tester.widget<Image>(find.byType(Image)).image.obtainKey(ImageConfiguration.empty);
    }

    final first = selection();
    final key = await cacheKey(SmartFileThumbnail.fromCrossFile(first));
    expect(await cacheKey(SmartFileThumbnail.fromCrossFile(first)), key);
    expect(await cacheKey(SmartFileThumbnail.fromCrossFile(selection())), isNot(key));

    Widget history(Object entry) => FilePathThumbnail(path: first.path, fileType: first.fileType, revision: entry);
    final entry = Object();
    final received = await cacheKey(history(entry));
    expect(await cacheKey(history(entry)), received);
    expect(await cacheKey(history(Object())), isNot(received));
  });
}
