import 'dart:io';

import 'package:flutter/foundation.dart';

/// 桌面上有没有托盘宿主（StatusNotifierWatcher）。
///
/// 没有的话托盘图标根本显示不出来，这时候「启动时最小化」会把窗口藏死，
/// 所以启动前先问一句：没宿主就照常显示窗口。
Future<bool> trayHostAvailable() async {
  if (!Platform.isLinux) return true;
  try {
    final result = await Process.run('gdbus', [
      'call',
      '--session',
      '--dest',
      'org.kde.StatusNotifierWatcher',
      '--object-path',
      '/StatusNotifierWatcher',
      '--method',
      'org.freedesktop.DBus.Properties.Get',
      'org.kde.StatusNotifierWatcher',
      'IsStatusNotifierHostRegistered',
    ]).timeout(const Duration(seconds: 2));
    return result.exitCode == 0 && '${result.stdout}'.contains('true');
  } catch (e) {
    debugPrint('[tray] 查询托盘宿主失败：$e');
    return false;
  }
}
