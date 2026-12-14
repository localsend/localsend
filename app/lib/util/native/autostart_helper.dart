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

final _logger = Logger('AutoStartHelper');

typedef _AutoStartState = ({bool enabled, bool startHidden});

_AutoStartState? _unpersistedFlatpakState;

bool _isFlatpak() => File('/.flatpak-info').existsSync();

Future<bool> enableAutoStart({required bool startHidden}) async {
  try {
    switch (defaultTargetPlatform) {
      case TargetPlatform.linux:
        if (_isFlatpak()) {
          return await _setFlatpakAutoStart(enabled: true, startHidden: startHidden);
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
    _logger.warning('Could not enable auto start', e);
    return false;
  }
}

Future<bool> disableAutoStart() async {
  try {
    switch (defaultTargetPlatform) {
      case TargetPlatform.linux:
        if (_isFlatpak()) {
          return await _setFlatpakAutoStart(enabled: false);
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
    _logger.warning('Could not disable auto start', e);
    return false;
  }
}

Future<bool> isAutoStartEnabled() async {
  switch (defaultTargetPlatform) {
    case TargetPlatform.linux:
      if (_isFlatpak()) {
        return _flatpakAutoStartState().enabled;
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
        final state = _flatpakAutoStartState();
        return state.enabled && state.startHidden;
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

Future<bool> _setFlatpakAutoStart({required bool enabled, bool startHidden = false}) async {
  final state = (enabled: enabled, startHidden: startHidden);
  final staged = _stageFlatpakAutoStartState(state);
  try {
    final confirmed = await _platformChannel.invokeMethod<bool>('requestBackgroundAutostart', {
      'autostart': enabled,
      if (enabled && startHidden) 'executable': Platform.resolvedExecutable,
    });
    if (confirmed != true) {
      _logger.warning('Background portal did not confirm the autostart change');
      return false;
    }

    _unpersistedFlatpakState = state;
    _publishFlatpakAutoStartState(staged);
  } finally {
    _discardFlatpakAutoStartStage(staged);
  }

  try {
    final packageInfo = await PackageInfo.fromPlatform();
    final legacyFile = File(_getLinuxFilePath(packageInfo.packageName));
    if (legacyFile.existsSync()) {
      legacyFile.deleteSync();
    }
  } catch (e) {
    _logger.fine('Could not remove legacy Flatpak autostart file', e);
  }
  return true;
}

_AutoStartState _flatpakAutoStartState() {
  final confirmed = _unpersistedFlatpakState;
  if (confirmed != null) {
    try {
      final staged = _stageFlatpakAutoStartState(confirmed);
      try {
        _publishFlatpakAutoStartState(staged);
      } finally {
        _discardFlatpakAutoStartStage(staged);
      }
    } catch (e) {
      _logger.warning('Could not stage Flatpak autostart state', e);
    }
    return confirmed;
  }
  try {
    final file = _flatpakAutoStartStateFile();
    if (file.existsSync()) {
      final data = jsonDecode(file.readAsStringSync());
      if (data is Map<String, dynamic>) {
        return (enabled: data['enabled'] == true, startHidden: data['startHidden'] == true);
      }
    }
  } catch (e) {
    _logger.warning('Could not read Flatpak autostart state', e);
  }
  return (enabled: false, startHidden: false);
}

File _stageFlatpakAutoStartState(_AutoStartState state) {
  final directory = _flatpakAutoStartStateFile().parent..createSync(recursive: true);
  final temporaryDirectory = directory.createTempSync('.autostart-');
  final staged = File('${temporaryDirectory.path}/state.json');
  try {
    staged.writeAsStringSync(jsonEncode({'enabled': state.enabled, 'startHidden': state.startHidden}), flush: true);
    return staged;
  } catch (_) {
    _discardFlatpakAutoStartStage(staged);
    rethrow;
  }
}

void _publishFlatpakAutoStartState(File staged) {
  try {
    staged.renameSync(_flatpakAutoStartStateFile().path);
    _unpersistedFlatpakState = null;
  } catch (e) {
    // The portal already applied the change. Retry saving it when settings reads it again.
    _logger.warning('Could not persist Flatpak autostart state', e);
  }
}

void _discardFlatpakAutoStartStage(File staged) {
  try {
    staged.parent.deleteSync(recursive: true);
  } catch (e) {
    _logger.fine('Could not remove temporary Flatpak autostart state', e);
  }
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

File _flatpakAutoStartStateFile() => File('${_getLinuxConfigDir()}/autostart_portal.json');
