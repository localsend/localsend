import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/util/destination_argument.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart' show ERROR_FILE_NOT_FOUND, HRESULT_FROM_WIN32, WindowsException;
import 'package:win32_registry/win32_registry.dart';

final _logger = Logger('ContextMenuHelper');

/// Adds LocalSend to the "Send to" menu and "Receive here" to the context menu of folders.
Future<bool> enableContextMenu() async {
  if (defaultTargetPlatform != TargetPlatform.windows) {
    return false;
  }

  try {
    // Before the shortcut, so that a failure keeps an existing shortcut unchanged.
    _withCurrentUser((currentUser) {
      for (final parent in _folderVerbParents) {
        _createFolderVerb(currentUser, parent);
      }
    });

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
    if (!await File(_getWindowsFilePath(_windowsFileName)).exists()) {
      throw Exception('Shortcut is missing');
    }
    return true;
  } catch (e) {
    _logger.severe('Failed to enable context menu: $e');
    _deleteFolderVerbs();
    return false;
  }
}

/// Updates the label of existing folder entries, which is stored in the registry, to the current language.
void updateContextMenuLanguage() {
  if (defaultTargetPlatform != TargetPlatform.windows) {
    return;
  }

  try {
    _withCurrentUser((currentUser) {
      for (final parent in _folderVerbParents) {
        final executable = _readFolderVerbExecutable(currentUser, parent);
        if (executable != null && p.equals(executable, Platform.resolvedExecutable)) {
          _createFolderVerb(currentUser, parent);
        }
      }
    });
  } catch (e) {
    _logger.warning('Failed to update the language of the context menu: $e');
  }
}

Future<bool> disableContextMenu() async {
  if (defaultTargetPlatform != TargetPlatform.windows) {
    return false;
  }

  // Remove as much as possible: the shortcut and the folder entries work independently of each other.
  bool success = _deleteFolderVerbs();
  try {
    final file = File(_getWindowsFilePath(_windowsFileName));
    if (await file.exists()) {
      await file.delete();
    }
  } catch (e) {
    _logger.warning('Failed to delete shortcut: $e');
    success = false;
  }
  return success;
}

/// Whether there is anything to disable, even if some of the entries are missing.
/// Returns `null` if the state could not be read.
Future<bool?> isContextMenuEnabled() async {
  switch (defaultTargetPlatform) {
    case TargetPlatform.windows:
      try {
        return await File(_getWindowsFilePath(_windowsFileName)).exists() ||
            _withCurrentUser((currentUser) => _folderVerbParents.any((parent) => _hasRemovableFolderVerb(currentUser, parent)));
      } catch (e) {
        _logger.warning('Failed to read the state of the context menu: $e');
        return null;
      }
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

void _createFolderVerb(RegistryKey currentUser, String parent) {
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

/// Returns `false` if an entry could not be removed.
bool _deleteFolderVerbs() {
  bool success = true;
  for (final parent in _folderVerbParents) {
    try {
      _withCurrentUser((currentUser) {
        if (_hasRemovableFolderVerb(currentUser, parent)) {
          currentUser.deleteKey('$parent\\$_folderVerb', recursive: true);
        }
      });
    } catch (e) {
      _logger.warning('Failed to delete folder entry in $parent: $e');
      success = false;
    }
  }
  return success;
}

/// Whether there is an entry, even if it is incomplete, which does not belong to another copy of LocalSend.
/// All copies share the same keys, so the last one in which the context menu has been enabled owns them.
bool _hasRemovableFolderVerb(RegistryKey currentUser, String parent) {
  if (!_folderVerbKeyExists(parent)) {
    return false;
  }
  final executable = _readFolderVerbExecutable(currentUser, parent);
  return executable == null || p.equals(executable, Platform.resolvedExecutable) || _isStaleExecutable(executable);
}

/// Whether [executable] has been moved or deleted.
/// A copy on a disconnected drive or share may still exist, so it is not stale.
bool _isStaleExecutable(String executable) {
  if (File(executable).existsSync()) {
    return false;
  }
  final root = p.rootPrefix(executable);
  // `Directory.existsSync` throws if a share is not available.
  return root.isEmpty || FileSystemEntity.isDirectorySync(root);
}

bool _folderVerbKeyExists(String parent) {
  try {
    Registry.openPath(RegistryHive.currentUser, path: '$parent\\$_folderVerb').close();
    return true;
  } on WindowsException catch (e) {
    // Any other error, e.g. a denied access, means that there is a key.
    return e.hr != HRESULT_FROM_WIN32(ERROR_FILE_NOT_FOUND);
  }
}

/// Returns the executable of [_folderVerbCommand] or `null` if there is no command.
String? _readFolderVerbExecutable(RegistryKey currentUser, String parent) {
  return switch (currentUser.getValue('', path: '$parent\\$_folderVerb\\command')) {
    StringValue(:final value) => value.split('"').elementAtOrNull(1),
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
