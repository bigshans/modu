import 'dart:io';

/// 托盘/窗口这些只在桌面上有意义，Android 上是 no-op
bool get isDesktop => Platform.isLinux || Platform.isMacOS || Platform.isWindows;
