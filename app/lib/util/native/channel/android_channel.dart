import 'dart:io';

import 'package:dart_mappable/dart_mappable.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';

part 'android_channel.mapper.dart';

const _methodChannel = MethodChannel('org.localsend.localsend_app/localsend');
const _clipboardEventChannel = EventChannel('org.localsend.localsend_app/clipboard_events');
final _logger = Logger('AndroidSaf');

/// From Android 10 and above, we need to use the Storage Access Framework (SAF) to access files due to the scoped storage.
/// SAF itself is available from Android 4.4 (API level 19).
/// We implemented our own algorithm to build encode and decode content URIs.
/// Older versions might also work but the encoded content URI is not guaranteed to work with our algorithm.
const contentUriMinSdk = 27;

Future<PickDirectoryResult?> pickDirectoryAndroid() async {
  final result = await _methodChannel.invokeMethod<Map>('pickDirectory');
  if (result == null) {
    return null;
  }

  return PickDirectoryResultMapper.fromJson({
    'directoryUri': result['directoryUri'],
    'files': (result['files'] as List).map((e) => FileInfoMapper.fromJson((e as Map).cast<String, dynamic>())).toList(),
  });
}

Future<String?> pickDirectoryPathAndroid() async {
  final result = await _methodChannel.invokeMethod<String>('pickDirectoryPath');
  return result;
}

Future<List<FileInfo>?> pickFilesAndroid() async {
  final result = await _methodChannel.invokeMethod<List>('pickFiles');
  if (result == null) {
    return null;
  }

  return result.map((e) => FileInfoMapper.fromJson((e as Map).cast<String, dynamic>())).toList();
}

/// Returns the global "Download" directory, e.g. /storage/emulated/0/Download.
Future<String?> getDownloadsDirectoryAndroid() async {
  try {
    return await _methodChannel.invokeMethod<String>('getDownloadsDirectory');
  } catch (e) {
    _logger.warning('Could not get downloads directory', e);
    return null;
  }
}

Future<bool> getSystemAnimationsStatusAndroid() async {
  return await _methodChannel.invokeMethod('isAnimationsEnabled') ?? true;
}

/// Requests the "Nearby devices" permission gating local network access on Android 17+.
/// Returns true when granted or when running on an older Android version.
Future<bool> requestLocalNetworkPermissionAndroid() async {
  try {
    return await _methodChannel.invokeMethod<bool>('requestLocalNetworkPermission') ?? false;
  } catch (e) {
    _logger.warning('Could not request local network permission', e);
    return false;
  }
}

Future<void> openContentUri({
  required String uri,
}) async {
  _logger.info('Opening content URI: $uri');
  await _methodChannel.invokeMethod('openContentUri', {
    'uri': uri,
  });
}

/// Tells MainActivity that the Dart side is now subscribed to the share_handler media stream,
/// so share intents that were held back during app start can be replayed.
Future<void> flushPendingShareIntentsAndroid() async {
  try {
    await _methodChannel.invokeMethod('shareIntentReady');
  } catch (e) {
    _logger.warning('Could not flush pending share intents', e);
  }
}

Future<void> openGallery() async {
  _logger.info('Opening gallery');
  await _methodChannel.invokeMethod('openGallery');
}

Future<int?> writeClipboardImageAndroid(Uint8List bytes) async {
  try {
    if (bytes.length > 512 * 1024) {
      final tempFile = File('${Directory.systemTemp.path}/localsend_clip_in_${DateTime.now().microsecondsSinceEpoch}.png');
      await tempFile.writeAsBytes(bytes, flush: true);
      try {
        return await _methodChannel.invokeMethod<int>('writeClipboardImage', {'filePath': tempFile.path});
      } finally {
        if (await tempFile.exists()) {
          await tempFile.delete();
        }
      }
    }
    return await _methodChannel.invokeMethod<int>('writeClipboardImage', {'bytes': bytes});
  } catch (e) {
    _logger.warning('Could not write clipboard image on Android', e);
    return null;
  }
}

class AndroidClipboardSnapshot {
  final bool unchanged;
  final int timestamp;
  final String? text;
  final Uint8List? imageBytes;

  const AndroidClipboardSnapshot({
    required this.unchanged,
    required this.timestamp,
    required this.text,
    required this.imageBytes,
  });
}

Future<AndroidClipboardSnapshot?> readClipboardSnapshotAndroid({int? sinceTimestamp}) async {
  try {
    final result = await _methodChannel.invokeMethod<Map>(
      'readClipboardSnapshot',
      sinceTimestamp == null ? null : {'sinceTimestamp': sinceTimestamp},
    );
    if (result == null) return null;
    final rawImage = result['imageBytes'];
    Uint8List? imageBytes = rawImage is Uint8List ? rawImage : null;
    final imagePath = result['imagePath'] as String?;
    if (imageBytes == null && imagePath != null) {
      final file = File(imagePath);
      if (await file.exists()) {
        try {
          imageBytes = await file.readAsBytes();
        } finally {
          await file.delete();
        }
      }
    }
    return AndroidClipboardSnapshot(
      unchanged: result['unchanged'] == true,
      timestamp: (result['timestamp'] as num?)?.toInt() ?? 0,
      text: result['text'] as String?,
      imageBytes: imageBytes,
    );
  } catch (e) {
    _logger.warning('Could not read clipboard snapshot on Android', e);
    return null;
  }
}

Future<void> setPeerConnectedAndroid(bool connected, {bool clipboardSyncEnabled = true}) async {
  try {
    await _methodChannel.invokeMethod('setPeerConnected', {
      'connected': connected,
      'clipboardSyncEnabled': clipboardSyncEnabled,
    });
  } catch (e) {
    _logger.warning('Could not update peer connected state', e);
  }
}

Stream<Map<String, dynamic>> androidClipboardEventsStream() {
  return _clipboardEventChannel.receiveBroadcastStream().map((event) {
    return (event as Map).cast<String, dynamic>();
  });
}

@MappableClass()
class PickDirectoryResult with PickDirectoryResultMappable {
  final String directoryUri;
  final List<FileInfo> files;

  PickDirectoryResult({
    required this.directoryUri,
    required this.files,
  });
}

@MappableClass()
class FileInfo with FileInfoMappable {
  final String name;
  final int size;
  final String uri;

  /// RFC 3339 in UTC. Null when the document provider does not know it.
  final String? lastModified;

  FileInfo({
    required this.name,
    required this.size,
    required this.uri,
    required this.lastModified,
  });
}
