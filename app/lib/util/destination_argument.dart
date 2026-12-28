import 'package:path/path.dart' as p;

/// Sets the folder in which received files are saved: `--destination=<folder>`.
///
/// Flag and folder are a single argument, so that an older running instance, which takes over the arguments
/// of a second start, ignores it instead of adding the folder to the files to send.
const destinationFlag = '--destination=';

/// Returns the folder of the last [destinationFlag] in [args] or `null` if there is none.
String? parseDestinationArgument(List<String> args) {
  for (final arg in args.reversed) {
    if (arg.startsWith(destinationFlag)) {
      final path = _cleanPath(arg.substring(destinationFlag.length));
      return path.isEmpty ? null : path;
    }
  }
  return null;
}

/// Makes the folders of [destinationFlag] absolute.
/// Must run in the started process: a running instance taking over [args] has another working directory.
List<String> resolveDestinationArguments(List<String> args) {
  return [
    for (final arg in args)
      if (arg.startsWith(destinationFlag) && parseDestinationArgument([arg]) != null)
        '$destinationFlag${p.normalize(p.absolute(parseDestinationArgument([arg])!))}'
      else
        arg,
  ];
}

/// Windows parses the end of `"--destination=C:\"` as an escaped quote, so the path arrives as `C:"`.
/// Quotes are not allowed in Windows paths, so this can only be the lost backslash.
String _cleanPath(String path) {
  final trimmed = path.trim();
  if (p.style == p.Style.windows && trimmed.endsWith('"')) {
    return '${trimmed.substring(0, trimmed.length - 1)}\\';
  }
  return trimmed;
}
