import 'dart:convert';

import 'package:localsend_isolates/model/file_type.dart';

/// Matches myFile (123) -> "myFile", " (123)"
final _fileNumberRegex = RegExp(r'^(.*)(?:(\s\(\d+\)))$');

extension FilePathStringExt on String {
  String get extension {
    final index = lastIndexOf('.');
    if (index != -1) {
      return substring(index + 1).toLowerCase();
    } else {
      return '';
    }
  }

  String get fileName {
    return replaceAll('\\', '/').split('/').last;
  }

  String withFileNameKeepExtension(String fileNameWithoutExt) {
    return fileNameWithoutExt.withExtension(extension);
  }

  String withExtension(String ext) {
    if (ext == '') {
      return this;
    } else {
      return '$this.$ext';
    }
  }

  String withCount(int count, {bool windows = false}) {
    int units(String value) => windows ? value.length : utf8.encode(value).length;

    final suffix = ' ($count)';
    final budget = 255 - suffix.length;
    final dot = lastIndexOf('.');
    // A leading dot belongs to the stem. If the extension alone would fill
    // the budget, shorten the whole name and keep the counter at the end.
    final keepExtension = dot > 0 && dot < length - 1 && units(substring(dot)) < budget;
    final ext = keepExtension ? substring(dot) : '';
    final name = keepExtension ? substring(0, dot) : this;
    final stem = _fileNumberRegex.firstMatch(name)?.group(1) ?? name;
    final available = budget - units(ext);
    if (units(stem) <= available) {
      return '$stem$suffix$ext';
    }

    var remaining = available;
    final prefix = StringBuffer();
    for (final rune in stem.runes) {
      remaining -= units(String.fromCharCode(rune));
      if (remaining < 0) {
        break;
      }
      prefix.writeCharCode(rune);
    }
    return '$prefix$suffix$ext';
  }

  String parentPath() {
    final parts = replaceAll('\\', '/').split('/');
    return parts.take(parts.length - 1).join('/');
  }

  FileType guessFileType() {
    switch (extension) {
      case 'bmp':
      case 'jpg':
      case 'jpeg':
      case 'heic':
      case 'png':
      case 'gif':
      case 'svg':
      case 'dng':
        return FileType.image;
      case 'mp4':
      case 'mov':
        return FileType.video;
      case 'pdf':
        return FileType.pdf;
      case 'txt':
        return FileType.text;
      case 'apk':
        return FileType.apk;
      default:
        return FileType.other;
    }
  }
}
