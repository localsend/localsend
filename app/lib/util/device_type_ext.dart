import 'package:flutter/material.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_isolates/model/device.dart';

extension DeviceTypeExt on DeviceType {
  String get accessibleName => switch (this) {
    DeviceType.mobile => t.settingsTab.network.mobileDevice,
    DeviceType.desktop => t.settingsTab.network.desktopComputer,
    DeviceType.web => t.settingsTab.network.webBrowser,
    DeviceType.headless => t.settingsTab.network.headlessDevice,
    DeviceType.server => t.settingsTab.network.server,
  };

  IconData get icon {
    return switch (this) {
      DeviceType.mobile => Icons.smartphone,
      DeviceType.desktop => Icons.computer,
      DeviceType.web => Icons.language,
      DeviceType.headless => Icons.terminal,
      DeviceType.server => Icons.dns,
    };
  }
}
