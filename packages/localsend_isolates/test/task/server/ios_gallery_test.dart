import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_isolates/src/task/server/file_saver.dart';
import 'package:photo_manager/photo_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const photoManager = MethodChannel('com.fluttercandies/photo_manager');
  const gal = MethodChannel('gal');

  late PermissionState currentPermission;
  late PermissionState requestedPermission;
  late List<(String, String, String?)> saves;
  late int permissionRequests;
  Future<void> Function(String? album)? onSave;

  setUp(() {
    currentPermission = PermissionState.authorized;
    requestedPermission = PermissionState.authorized;
    permissionRequests = 0;
    saves = [];
    onSave = null;
    messenger.setMockMethodCallHandler(photoManager, (call) async {
      expect(call.arguments['iosAccessLevel'], IosAccessLevel.readWrite.index + 1);
      switch (call.method) {
        case 'getPermissionState':
          return currentPermission.index;
        case 'requestPermissionExtend':
          permissionRequests++;
          return requestedPermission.index;
        default:
          throw MissingPluginException(call.method);
      }
    });
    messenger.setMockMethodCallHandler(gal, (call) async {
      if (call.method == 'requestPermission') {
        return true;
      }
      final path = call.arguments['path'] as String;
      final album = call.arguments['album'] as String?;
      saves.add((call.method, path, album));
      await onSave?.call(album);
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(photoManager, null);
    messenger.setMockMethodCallHandler(gal, null);
  });

  test('saves photos to the LocalSend album with full access', () async {
    await saveToIosPhotoLibrary('/tmp/photo.jpg', isImage: true);

    expect(saves, [('putImage', '/tmp/photo.jpg', 'LocalSend')]);
    expect(permissionRequests, 0);
  });

  test('requests access on the first video save', () async {
    currentPermission = PermissionState.notDetermined;

    await saveToIosPhotoLibrary('/tmp/video.mp4', isImage: false);

    expect(saves, [('putVideo', '/tmp/video.mp4', 'LocalSend')]);
    expect(permissionRequests, 1);
  });

  for (final permission in [PermissionState.limited, PermissionState.denied]) {
    test('still saves to the library with ${permission.name} access', () async {
      currentPermission = permission;

      await saveToIosPhotoLibrary('/tmp/photo.jpg', isImage: true);

      expect(saves, [('putImage', '/tmp/photo.jpg', null)]);
      expect(permissionRequests, 0);
    });
  }

  test('still saves to the library when adding to an album fails', () async {
    onSave = (album) async {
      if (album != null) {
        throw PlatformException(code: 'UNEXPECTED');
      }
    };

    await saveToIosPhotoLibrary('/tmp/photo.jpg', isImage: true);

    expect(saves, [
      ('putImage', '/tmp/photo.jpg', 'LocalSend'),
      ('putImage', '/tmp/photo.jpg', null),
    ]);
  });

  test('serializes saves that can create the album', () async {
    final firstSaveStarted = Completer<void>();
    final releaseFirstSave = Completer<void>();
    onSave = (_) async {
      if (saves.length == 1) {
        firstSaveStarted.complete();
        await releaseFirstSave.future;
      }
    };

    final first = saveToIosPhotoLibrary('/tmp/first.jpg', isImage: true);
    await firstSaveStarted.future;
    final second = saveToIosPhotoLibrary('/tmp/second.jpg', isImage: true);
    await Future<void>.delayed(Duration.zero);
    expect(saves, [('putImage', '/tmp/first.jpg', 'LocalSend')]);

    releaseFirstSave.complete();
    await Future.wait([first, second]);
    expect(saves, [
      ('putImage', '/tmp/first.jpg', 'LocalSend'),
      ('putImage', '/tmp/second.jpg', 'LocalSend'),
    ]);
  });
}
