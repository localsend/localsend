import 'dart:io';

import 'package:logging/logging.dart';

final _logger = Logger('CmdHelper');

/// Runs [commands] in cmd having admin privileges.
Future<void> runWindowsCommandAsAdmin(List<String> commands) async {
  try {
    // Single quotes in the commands are doubled so that they cannot
    // terminate the single-quoted PowerShell literal early and inject
    // arbitrary PowerShell code; cmd still receives the original text.
    final escapedCommands = commands.join(' & ').replaceAll("'", "''");
    await Process.run('powershell', [
      '-Command',
      "Start-Process -Verb RunAs cmd.exe -Args '/c', '$escapedCommands & echo. & pause'",
    ]);
  } catch (e) {
    _logger.warning('Could not run command as admin', e);
  }
}
