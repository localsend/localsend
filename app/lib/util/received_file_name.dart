import 'package:path/path.dart' as p;

/// Keep the sender's relative folders, but show the name actually saved on disk.
String receivedFileName(String requested, String? path) {
  if (path == null || path.isEmpty || path.startsWith('content://')) return requested;

  final name = p.basename(path);
  return requested.substring(0, requested.lastIndexOf(RegExp(r'[/\\]')) + 1) + name;
}
