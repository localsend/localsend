import 'package:path/path.dart' as p;

/// Only native directory separators become slashes in a transfer name.
/// A backslash in a POSIX filename is part of the name.
String sendPath(String path, {String? from, p.Context? context}) {
  final paths = context ?? p.context;
  if (from == null) {
    return paths.basename(path);
  }
  return paths.split(paths.relative(path, from: from)).join('/');
}
