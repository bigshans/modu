import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:webkit_webview_wayland_view/webkit_webview_wayland_view.dart';

/// 内嵌浏览（Linux 桌面是 WebKitGTK）落盘的缓存与网站数据。
///
/// WebKitGTK 在 Linux 上按 `g_get_prgname` 建目录：应用数据目录里放网站数据
/// （localStorage、IndexedDB、Service Worker、HSTS、Cookie 等），缓存目录里放
/// HTTP 磁盘缓存。2026-12-28 在本机确认的布局：
///
/// - `$XDG_DATA_HOME/com.aerian.rss_reader/`：`localstorage`、`databases/indexeddb`、
///   `serviceworkers`、`storage`、`mediakeys`、`hsts-storage.sqlite` 等
/// - `$XDG_CACHE_HOME/com.aerian.rss_reader/`：`WebKitCache`、`CacheStorage`、`dom-cache`
///
/// 注意数据目录和墨读RSS 自己的数据库（rss_reader.db）、图标缓存、托盘图标是
/// 同一个目录，所以统计只挑 WebKit 自己的子项，绝不能整个目录删。
class WebCache {
  WebCache._();

  /// 目前只接了 Linux 的 WebKitGTK；其他平台先不显示/不清理
  static bool get supported => _isLinux;

  static bool get _isLinux => debugIsLinux ?? Platform.isLinux;

  /// 测试用：伪造平台，别去碰真实的 WebKit 插件和用户目录
  @visibleForTesting
  static bool? debugIsLinux;

  /// 测试用：替换占用统计 / 清理动作
  @visibleForTesting
  static Future<int> Function()? debugUsage;
  @visibleForTesting
  static Future<void> Function()? debugClear;

  /// WebKitGTK 在数据目录下的子项（名字来自 WebKit 源码/实机目录），
  /// 目录里其余文件是应用自己的数据，不能动。
  static const websiteDataNames = <String>[
    'databases',
    'localstorage',
    'serviceworkers',
    'mediakeys',
    'storage',
    'hsts-storage.sqlite',
    'hsts-storage.sqlite-shm',
    'hsts-storage.sqlite-wal',
    'cookies.sqlite',
    'cookies.sqlite-shm',
    'cookies.sqlite-wal',
    'itp',
    'dom-cache',
    'deviceidhashsalts',
    'resourcemonitorthrottler',
  ];

  /// 统计 WebKit 网页缓存与网站数据占用的字节数。
  static Future<int> diskUsage() async {
    final hook = debugUsage;
    if (hook != null) return hook();
    if (!_isLinux) return 0;
    try {
      final data = await getApplicationSupportDirectory();
      final cache = await getApplicationCacheDirectory();
      return await diskUsageIn(dataDir: data.path, cacheDir: cache.path);
    } catch (_) {
      return 0;
    }
  }

  /// 统计指定目录下的 WebKit 数据（纯文件操作，方便单测）。
  ///
  /// [dataDir] 里只算 [websiteDataNames] 列出的子项；[cacheDir] 整个属于 WebKit。
  static Future<int> diskUsageIn({
    required String dataDir,
    required String cacheDir,
  }) async {
    var total = 0;
    for (final name in websiteDataNames) {
      total += await _pathSize(p.join(dataDir, name));
    }
    total += await _pathSize(cacheDir);
    return total;
  }

  static Future<int> _pathSize(String path) async {
    final type = await FileSystemEntity.type(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return 0;
    if (type == FileSystemEntityType.file) {
      try {
        return await File(path).length();
      } catch (_) {
        return 0;
      }
    }
    if (type != FileSystemEntityType.directory) return 0;
    var total = 0;
    try {
      await for (final e in Directory(path).list(
        recursive: true,
        followLinks: false,
      )) {
        if (e is! File) continue;
        try {
          total += await e.length();
        } catch (_) {}
      }
    } catch (_) {}
    return total;
  }

  /// 清空 WebKit 的缓存与网站数据。
  ///
  /// 走插件自带的 `clearAll`：先关掉所有内嵌 webview，再经 WebKit 自己的
  /// WebsiteDataManager 清 `WEBKIT_WEBSITE_DATA_ALL`（磁盘缓存、Cookie、localStorage、
  /// IndexedDB、Service Worker 等）。返回 false 表示清理没发起成功。
  static Future<bool> clear() async {
    final hook = debugClear;
    if (hook != null) {
      await hook();
      return true;
    }
    if (!_isLinux) return false;
    try {
      await WebkitWindow.clearAll();
      return true;
    } catch (_) {
      return false;
    }
  }
}
