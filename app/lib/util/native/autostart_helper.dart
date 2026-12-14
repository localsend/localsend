import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/util/native/macos_channel.dart';
import 'package:logging/logging.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:win32_registry/win32_registry.dart';

const startHiddenFlag = '--hidden';

const _platformChannel = MethodChannel('org.localsend.localsend_app/platform');
const _flatpakAutostartStateFileName = 'autostart_portal.json';

final _logger = Logger('AutoStartHelper');

bool _isFlatpak() => File('/.flatpak-info').existsSync();

Future<bool> enableAutoStart({required bool startHidden}) async {
  try {
    switch (defaultTargetPlatform) {
      case TargetPlatform.linux:
        if (_isFlatpak()) {
          return await _enableFlatpakAutoStart(startHidden: startHidden);
        }
        final packageInfo = await PackageInfo.fromPlatform();
        final contents =
            '''
[Desktop Entry]
Type=Application
Name=${packageInfo.appName}
Comment=${packageInfo.appName} startup script
Icon=${packageInfo.packageName}
Exec=${Platform.resolvedExecutable}${startHidden ? ' $startHiddenFlag' : ''}
StartupNotify=false
Terminal=false
''';
        final file = File(_getLinuxFilePath(packageInfo.packageName));
        if (!file.parent.existsSync()) {
          file.parent.createSync(recursive: true);
        }
        file.writeAsStringSync(contents);
        return true;
      case TargetPlatform.macOS:
        await setLaunchAtLogin(true);
        await setLaunchAtLoginMinimized(startHidden);
        return true;
      case TargetPlatform.windows:
        _getWindowsRegistryKey().createValue(
          RegistryValue.string(
            _windowsRegistryKeyValue,
            '"${Platform.resolvedExecutable}"${startHidden ? ' $startHiddenFlag' : ''}',
          ),
        );
        return true;
      default:
        return false;
    }
  } catch (e) {
    _logger.warning('Could enable auto start', e);
    return false;
  }
}

Future<bool> disableAutoStart() async {
  try {
    switch (defaultTargetPlatform) {
      case TargetPlatform.linux:
        if (_isFlatpak()) {
          return await _disableFlatpakAutoStart();
        }
        final packageInfo = await PackageInfo.fromPlatform();
        final file = File(_getLinuxFilePath(packageInfo.packageName));
        if (file.existsSync()) {
          file.deleteSync();
        }
        break;
      case TargetPlatform.macOS:
        await setLaunchAtLogin(false);
        break;
      case TargetPlatform.windows:
        _getWindowsRegistryKey().deleteValue(_windowsRegistryKeyValue);
        break;
      default:
        break;
    }
    return true;
  } catch (e) {
    _logger.warning('Could disable auto start', e);
    return false;
  }
}

Future<bool> isAutoStartEnabled() async {
  switch (defaultTargetPlatform) {
    case TargetPlatform.linux:
      if (_isFlatpak()) {
        return _readFlatpakAutoStartState()?.enabled ?? false;
      }
      final packageInfo = await PackageInfo.fromPlatform();
      return File(_getLinuxFilePath(packageInfo.packageName)).existsSync();
    case TargetPlatform.macOS:
      return await getLaunchAtLogin();
    case TargetPlatform.windows:
      return _getWindowsRegistryKey().getStringValue(_windowsRegistryKeyValue)?.contains(Platform.resolvedExecutable) ?? false;
    default:
      return false;
  }
}

Future<bool> isAutoStartHidden() async {
  switch (defaultTargetPlatform) {
    case TargetPlatform.linux:
      if (_isFlatpak()) {
        final state = _readFlatpakAutoStartState();
        return state != null && state.enabled && state.startHidden;
      }
      final packageInfo = await PackageInfo.fromPlatform();
      final file = File(_getLinuxFilePath(packageInfo.packageName));
      if (!file.existsSync()) {
        return false;
      }
      return file.readAsStringSync().contains(startHiddenFlag);
    case TargetPlatform.macOS:
      return await getLaunchAtLoginMinimized();
    case TargetPlatform.windows:
      return _getWindowsRegistryKey().getStringValue(_windowsRegistryKeyValue)?.contains(startHiddenFlag) ?? false;
    default:
      return false;
  }
}

Future<bool> _enableFlatpakAutoStart({required bool startHidden}) async {
  final args = <String, dynamic>{
    'autostart': true,
    if (startHidden) 'commandline': [Platform.resolvedExecutable, startHiddenFlag],
  };

  final result = await _platformChannel.invokeMapMethod<String, dynamic>('requestBackgroundAutostart', args);
  final response = result?['response'] as int?;
  final autostartGranted = result?['autostart'] as bool? ?? false;
  if (response != 0 || !autostartGranted) {
    _logger.warning('Background portal denied or failed autostart request (response: $response, autostart: $autostartGranted)');
    return false;
  }

  _writeFlatpakAutoStartState(enabled: true, startHidden: startHidden);
  await _deleteLegacyFlatpakAutoStartFile();
  return true;
}

Future<bool> _disableFlatpakAutoStart() async {
  final result = await _platformChannel.invokeMapMethod<String, dynamic>('requestBackgroundAutostart', {'autostart': false});
  if (result == null) {
    return false;
  }

  final response = result['response'] as int?;
  final autostartStillEnabled = result['autostart'] as bool? ?? (response != 0);
  if (autostartStillEnabled) {
    _logger.warning('Background portal did not disable autostart (response: $response)');
    return false;
  }

  final stateFile = File(_getFlatpakAutoStartStateFilePath());
  if (stateFile.existsSync()) {
    stateFile.deleteSync();
  }
  await _deleteLegacyFlatpakAutoStartFile();
  return true;
}

Future<void> _deleteLegacyFlatpakAutoStartFile() async {
  try {
    final packageInfo = await PackageInfo.fromPlatform();
    final legacyFile = File(_getLinuxFilePath(packageInfo.packageName));
    if (legacyFile.existsSync()) {
      legacyFile.deleteSync();
    }
  } catch (e) {
    _logger.fine('Could not remove legacy Flatpak autostart file', e);
  }
}

({bool enabled, bool startHidden})? _readFlatpakAutoStartState() {
  try {
    final file = File(_getFlatpakAutoStartStateFilePath());
    if (!file.existsSync()) {
      return null;
    }
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map<String, dynamic>) {
      return null;
    }
    return (
      enabled: decoded['enabled'] == true,
      startHidden: decoded['startHidden'] == true,
    );
  } catch (e) {
    _logger.warning('Could not read Flatpak autostart state', e);
    return null;
  }
}

void _writeFlatpakAutoStartState({required bool enabled, required bool startHidden}) {
  final file = File(_getFlatpakAutoStartStateFilePath());
  if (!file.parent.existsSync()) {
    file.parent.createSync(recursive: true);
  }
  file.writeAsStringSync(jsonEncode({'enabled': enabled, 'startHidden': startHidden}));
}

const _windowsRegistryKeyValue = 'LocalSend';

RegistryKey _getWindowsRegistryKey() {
  return Registry.openPath(
    RegistryHive.currentUser,
    path: r'Software\Microsoft\Windows\CurrentVersion\Run',
    desiredAccessRights: AccessRights.allAccess,
  );
}

String _getLinuxConfigDir() {
  // XDG base directory paths must be absolute; unset, empty, or relative values fall back to $HOME/.config.
  // https://specifications.freedesktop.org/basedir/latest/#basics
  final configHome = Platform.environment['XDG_CONFIG_HOME'];
  return configHome == null || configHome.isEmpty || !Directory(configHome).isAbsolute ? '${Platform.environment['HOME']}/.config' : configHome;
}

String _getLinuxFilePath(String appName) {
  return '${_getLinuxConfigDir()}/autostart/$appName.desktop';
}

String _getFlatpakAutoStartStateFilePath() {
  return '${_getLinuxConfigDir()}/$_flatpakAutostartStateFileName';
}
