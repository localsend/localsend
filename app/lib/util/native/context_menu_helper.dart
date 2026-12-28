import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/util/destination_argument.dart';
import 'package:logging/logging.dart';
import 'package:win32_registry/win32_registry.dart';

final _logger = Logger('ContextMenuHelper');

/// Adds LocalSend to the "Send to" menu and "Receive here" to the context menu of folders.
Future<bool> enableContextMenu() async {
  if (defaultTargetPlatform != TargetPlatform.windows) {
    return false;
  }

  try {
    final String script =
        '''
\$TargetPath = "${Platform.resolvedExecutable}"
\$ShortcutFile = "${_getWindowsFilePath(_windowsFileName)}"
\$WScriptShell = New-Object -ComObject WScript.Shell
\$Shortcut = \$WScriptShell.CreateShortcut(\$ShortcutFile)
\$Shortcut.TargetPath = \$TargetPath
\$Shortcut.Save()
''';
    final result = await Process.run('powershell', ['-Command', script]);
    if (result.stderr != null && result.stderr!.isNotEmpty) {
      throw Exception('Failed to create shortcut: ${result.stderr}');
    }
    _createFolderVerbs();
    return await isContextMenuEnabled();
  } catch (e) {
    _logger.severe('Failed to enable context menu: $e');
    return false;
  }
}

Future<bool> disableContextMenu() async {
  try {
    switch (defaultTargetPlatform) {
      case TargetPlatform.windows:
        final file = File(_getWindowsFilePath(_windowsFileName));
        if (await file.exists()) {
          await file.delete();
        }
        _deleteFolderVerbs();
        return true;
      default:
        return false;
    }
  } catch (e) {
    _logger.warning('Failed to disable context menu: $e');
    return false;
  }
}

Future<bool> isContextMenuEnabled() async {
  switch (defaultTargetPlatform) {
    case TargetPlatform.windows:
      return await File(_getWindowsFilePath(_windowsFileName)).exists() && _folderVerbsExist();
    default:
      return false;
  }
}

const _windowsFileName = 'LocalSend';

String _getWindowsFilePath(String appName) {
  final appData = Platform.environment['APPDATA'];
  return '$appData/Microsoft/Windows/SendTo/$appName.lnk';
}

const _folderVerb = 'LocalSend.ReceiveHere';

/// The context menu of a folder and of the empty space inside an opened folder.
const _folderVerbParents = [
  r'Software\Classes\Directory\shell',
  r'Software\Classes\Directory\Background\shell',
];

/// `%V` is replaced by Windows with the path of the folder.
String get _folderVerbCommand => '"${Platform.resolvedExecutable}" "$destinationFlag%V"';

void _createFolderVerbs() {
  _withCurrentUser((currentUser) {
    for (final parent in _folderVerbParents) {
      final verbKey = currentUser.createKey('$parent\\$_folderVerb');
      try {
        verbKey.createValue(RegistryValue.string('MUIVerb', t.settingsTab.receive.receiveHere));
        verbKey.createValue(RegistryValue.string('Icon', '"${Platform.resolvedExecutable}"'));
        // Only one folder can be the destination.
        verbKey.createValue(const RegistryValue.string('MultiSelectModel', 'Single'));

        final commandKey = verbKey.createKey('command');
        try {
          commandKey.createValue(RegistryValue.string('', _folderVerbCommand));
        } finally {
          commandKey.close();
        }
      } finally {
        verbKey.close();
      }
    }
  });
}

void _deleteFolderVerbs() {
  _withCurrentUser((currentUser) {
    for (final parent in _folderVerbParents) {
      if (_readFolderVerbCommand(currentUser, parent) != null) {
        currentUser.deleteKey('$parent\\$_folderVerb', recursive: true);
      }
    }
  });
}

bool _folderVerbsExist() {
  return _withCurrentUser((currentUser) {
    return _folderVerbParents.every((parent) => _readFolderVerbCommand(currentUser, parent) == _folderVerbCommand);
  });
}

String? _readFolderVerbCommand(RegistryKey currentUser, String parent) {
  return switch (currentUser.getValue('', path: '$parent\\$_folderVerb\\command')) {
    StringValue(:final value) => value,
    _ => null,
  };
}

T _withCurrentUser<T>(T Function(RegistryKey currentUser) block) {
  final key = Registry.currentUser;
  try {
    return block(key);
  } finally {
    key.close();
  }
}
