import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

/// 应用内全屏时接管系统外壳：
/// - Android：隐藏状态栏 / 导航栏（immersive sticky）；iOS 的全屏由系统播放器自己管。
/// - 桌面：把应用窗口切成整窗全屏，退出时恢复。
///
/// 所有平台都吞掉异常：拿不到窗口/系统栏权限时，页面本身仍按全屏布局显示。
Future<void> enterAppFullscreen() async {
  if (Platform.isAndroid) {
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } catch (_) {}
    return;
  }
  if (Platform.isLinux || Platform.isMacOS || Platform.isWindows) {
    try {
      WindowManager.instance.getCurrent()?.isFullScreen = true;
    } catch (_) {}
  }
}

Future<void> exitAppFullscreen() async {
  if (Platform.isAndroid) {
    try {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } catch (_) {}
    return;
  }
  if (Platform.isLinux || Platform.isMacOS || Platform.isWindows) {
    try {
      WindowManager.instance.getCurrent()?.isFullScreen = false;
    } catch (_) {}
  }
}

/// 发起进/退但不等结果，供同步回调里调用。
void enterAppFullscreenInBackground() {
  unawaited(enterAppFullscreen());
}

void exitAppFullscreenInBackground() {
  unawaited(exitAppFullscreen());
}
