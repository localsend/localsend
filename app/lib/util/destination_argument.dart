import 'dart:io';

import 'package:path/path.dart' as p;

/// Sets the folder in which received files are saved: `--destination=<folder>`.
///
/// Flag and folder are a single argument, so that an older running instance, which takes over the arguments
/// of a second start, ignores it instead of adding the folder to the files to send.
const destinationFlag = '--destination=';

/// Returns the folder of the last [destinationFlag] in [args] or `null` if there is none.
String? parseDestinationArgument(List<String> args) {
  final index = _findDestinationFlags(args).lastOrNull;
  if (index == null) {
    return null;
  }
  final path = _readPath(args[index]);
  return path.isEmpty ? null : path;
}

/// Makes the folders of [destinationFlag] absolute.
/// Must run in the started process: a running instance taking over [args] has another working directory.
List<String> resolveDestinationArguments(List<String> args) {
  final resolved = [...args];
  for (final index in _findDestinationFlags(args)) {
    final path = _readPath(args[index]);
    if (path.isNotEmpty) {
      resolved[index] = '$destinationFlag${_toAbsolute(path)}';
    }
  }
  return resolved;
}

/// Returns the indices of [destinationFlag] in [args].
/// Skips the values of other flags, e.g. the message of `--text "--destination=."`.
/// Must assign the values to the flags in the same way as `LoadSelectionFromArgsAction`.
Iterable<int> _findDestinationFlags(List<String> args) sync* {
  bool nextShare = false;
  bool nextText = false;
  for (final (index, arg) in args.indexed) {
    if (arg == '--share') {
      nextShare = true;
    } else if (arg == '--text' || arg == '-t') {
      nextText = true;
    } else if (nextShare) {
      nextShare = false;
    } else if (nextText) {
      nextText = false;
    } else if (arg.startsWith(destinationFlag)) {
      yield index;
    }
  }
}

String _readPath(String arg) {
  final path = arg.substring(destinationFlag.length);
  if (p.style != p.Style.windows) {
    // Whitespace may belong to the folder name.
    return path;
  }

  // Windows ignores trailing spaces, but leading spaces and other whitespace, e.g. U+3000, belong to the folder name.
  final trimmed = path.replaceFirst(RegExp(r' +$'), '');
  if (trimmed.endsWith('"')) {
    // Windows parses the end of `"--destination=C:\"` as an escaped quote, so the path arrives as `C:"`.
    // Quotes are not allowed in Windows paths, so this can only be the lost backslash.
    return '${trimmed.substring(0, trimmed.length - 1)}\\';
  }
  return trimmed;
}

String _toAbsolute(String path) {
  final absolute = p.absolute(path);
  if (p.style != p.Style.windows && p.split(absolute).contains('..')) {
    // `link/..` is the parent folder of the target of the link, so it cannot be removed without following the link.
    try {
      return Directory(absolute).resolveSymbolicLinksSync();
    } on FileSystemException {
      return absolute;
    }
  }
  return p.normalize(absolute);
}
