@TestOn('windows')
library;

import 'dart:ffi';
import 'dart:typed_data';

import 'package:localsend_app/util/native/windows_file_clipboard.dart';
import 'package:test/test.dart';
import 'package:win32/win32.dart' as win;

void main() {
  group('writeBottomUpBgraRow', () {
    test('swaps red and blue and flips rows', () {
      // 2x2 image, RGBA bytes read as little-endian words (0xAABBGGRR).
      final pixels = Uint32List.fromList([
        0xff0000ff, // top-left: red
        0x8000ff00, // top-right: green, half alpha
        0xffff0000, // bottom-left: blue
        0x00332211, // bottom-right: transparent, R=0x11 G=0x22 B=0x33
      ]);
      final dst = Uint32List(4);
      for (int y = 0; y < 2; y++) {
        writeBottomUpBgraRow(pixels, dst, 2, 2, y);
      }

      // The DIB is bottom-up, so the bottom row comes first; words are 0xAARRGGBB.
      expect(dst, [
        0xff0000ff, // blue
        0x00112233,
        0xffff0000, // red
        0x8000ff00, // green
      ]);
    });
  });

  group('allocateFileDrop', () {
    test('writes a wide DROPFILES list with a double NUL terminator', () {
      const filePath = r'C:\Users\Test\Downloads\photo – 1.jpg';
      final block = allocateFileDrop(filePath);
      try {
        final data = win.GlobalLock(block);
        expect(data, isNot(nullptr));
        try {
          final header = data.cast<win.DROPFILES>().ref;
          final headerSize = sizeOf<win.DROPFILES>();
          expect(header.pFiles, headerSize);
          expect(header.fWide, 1);

          final units = filePath.codeUnits;
          final names = (data.cast<Uint8>() + headerSize).cast<Uint16>().asTypedList(units.length + 2);
          expect(String.fromCharCodes(names.sublist(0, units.length)), filePath);
          expect(names.sublist(units.length), [0, 0]);
        } finally {
          win.GlobalUnlock(block);
        }
      } finally {
        win.GlobalFree(block);
      }
    });
  });
}
