import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:meta/meta.dart';
import 'package:win32/win32.dart' as win;
import 'package:window_manager/window_manager.dart';

typedef IsCurrent = bool Function();

/// Build the data before opening the clipboard. Until SetClipboardData succeeds
/// the caller owns the movable allocation, including on cancellation.
Future<void> _publish(int format, Pointer block, IsCurrent current) async {
  var transferred = false;
  try {
    if (!current()) return;
    final owner = await windowManager.getId();
    if (owner == 0) throw StateError('Missing clipboard owner');
    for (var attempt = 0; ; attempt++) {
      if (!current()) return;
      if (win.OpenClipboard(owner) != 0) break;
      if (attempt >= 5) throw StateError('Clipboard busy');
      await Future<void>.delayed(const Duration(milliseconds: 12));
    }
    try {
      if (win.EmptyClipboard() == 0 || win.SetClipboardData(format, block.address) == 0) {
        throw StateError('Could not set clipboard data');
      }
      transferred = true;
    } finally {
      win.CloseClipboard();
    }
  } finally {
    if (!transferred) win.GlobalFree(block);
  }
}

Future<void> copyWindowsFile(String filePath, IsCurrent current) async {
  await _publish(win.CF_HDROP, allocateFileDrop(filePath), current);
}

/// Allocate a CF_HDROP block. The caller owns it until SetClipboardData succeeds.
Pointer allocateFileDrop(String filePath) {
  final headerSize = sizeOf<win.DROPFILES>();
  final units = filePath.codeUnits;
  // GHND zero-initializes the block, including both terminating UTF-16 NULs.
  final block = win.GlobalAlloc(win.GHND, headerSize + (units.length + 2) * sizeOf<Uint16>());
  if (block == nullptr) {
    throw StateError('GlobalAlloc failed');
  }
  try {
    final data = win.GlobalLock(block);
    if (data == nullptr) {
      throw StateError('GlobalLock failed');
    }
    try {
      data.cast<win.DROPFILES>().ref
        ..pFiles = headerSize
        ..fWide = 1;
      final names = (data.cast<Uint8>() + headerSize).cast<Uint16>();
      names.asTypedList(units.length).setAll(0, units);
    } finally {
      win.GlobalUnlock(block);
    }
    return block;
  } catch (_) {
    win.GlobalFree(block);
    rethrow;
  }
}

/// Decode the original once. The Windows clipboard accepts a packed DIB
/// directly, so there is no PNG encoding, temporary file or second decode.
///
/// Some files classified as images (e.g. SVG, HEIC, DNG) cannot be decoded
/// by Flutter on Windows. Those are copied as a file instead.
Future<void> copyWindowsImage(String filePath, IsCurrent current) async {
  final encoded = await File(filePath).readAsBytes();
  if (!current()) return;
  final jpeg = encoded.length >= 2 && encoded[0] == 0xff && encoded[1] == 0xd8;
  final ui.FrameInfo frame;
  try {
    final codec = await ui.instantiateImageCodec(encoded);
    try {
      if (!current()) return;
      frame = await codec.getNextFrame();
    } finally {
      codec.dispose();
    }
  } catch (_) {
    if (!current()) return;
    await copyWindowsFile(filePath, current);
    return;
  }
  final image = frame.image;
  final width = image.width;
  final height = image.height;
  final ByteData? bytes;
  try {
    if (!current()) return;
    bytes = await image.toByteData(
      format: jpeg ? ui.ImageByteFormat.rawRgba : ui.ImageByteFormat.rawStraightRgba,
    );
  } finally {
    image.dispose();
  }
  if (!current()) return;
  if (bytes == null || bytes.lengthInBytes != width * height * 4) {
    throw const FormatException('Invalid image data');
  }
  final pixels = bytes.buffer.asUint32List(bytes.offsetInBytes, width * height);
  final block = await _makeDib(pixels, width, height, !jpeg, current);
  if (block != nullptr) {
    await _publish(jpeg ? win.CF_DIB : win.CF_DIBV5, block, current);
  }
}

Future<Pointer> _makeDib(Uint32List pixels, int width, int height, bool alpha, IsCurrent current) async {
  final header = alpha ? sizeOf<win.BITMAPV5HEADER>() : sizeOf<win.BITMAPINFOHEADER>();
  final block = win.GlobalAlloc(win.GHND, header + pixels.lengthInBytes);
  if (block == nullptr) throw StateError('Image allocation failed');
  var ready = false;
  try {
    final data = win.GlobalLock(block);
    if (data == nullptr) throw StateError('Image lock failed');
    try {
      // BITMAPV5HEADER starts with the same fields as BITMAPINFOHEADER.
      data.cast<win.BITMAPINFOHEADER>().ref
        ..biSize = header
        ..biWidth = width
        ..biHeight = height
        ..biPlanes = 1
        ..biBitCount = 32
        ..biCompression = alpha ? win.BI_BITFIELDS : win.BI_RGB
        ..biSizeImage = pixels.lengthInBytes;
      if (alpha) {
        data.cast<win.BITMAPV5HEADER>().ref
          ..bV5RedMask = 0x00ff0000
          ..bV5GreenMask = 0x0000ff00
          ..bV5BlueMask = 0x000000ff
          ..bV5AlphaMask = 0xff000000
          ..bV5CSType =
              0x73524742 // LCS_sRGB
          ..bV5Intent = 4; // LCS_GM_IMAGES
      }
      // Flutter gives top-down RGBA. Write bottom-up BGRA for older paste
      // targets, yielding between batches so large images do not freeze input.
      final dst = (data.cast<Uint8>() + header).cast<Uint32>().asTypedList(pixels.length);
      final slice = Stopwatch()..start();
      for (int y = 0; y < height; y++) {
        writeBottomUpBgraRow(pixels, dst, width, height, y);
        if ((y & 31) == 31 && slice.elapsedMilliseconds >= 5) {
          await Future<void>.delayed(Duration.zero);
          if (!current()) return nullptr;
          slice.reset();
        }
      }
      ready = true;
      return block;
    } finally {
      win.GlobalUnlock(block);
    }
  } finally {
    if (!ready) win.GlobalFree(block);
  }
}

/// Copies row [y] of top-down RGBA [pixels] into [dst] as a bottom-up BGRA DIB row.
///
/// Pixels are read as little-endian 32-bit words, so RGBA bytes are 0xAABBGGRR
/// and the result 0xAARRGGBB is BGRA in memory.
@visibleForTesting
void writeBottomUpBgraRow(Uint32List pixels, Uint32List dst, int width, int height, int y) {
  final src = y * width;
  final out = (height - 1 - y) * width;
  for (int x = 0; x < width; x++) {
    final v = pixels[src + x];
    dst[out + x] = (v & 0xff00ff00) | ((v & 0xff) << 16) | ((v >> 16) & 0xff);
  }
}
