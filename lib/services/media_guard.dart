import 'dart:async';

/// 全局媒体暂停登记处：内嵌浏览器页面、阅读页内联播放器都挂在这里。
/// 应用切后台 / 收进托盘 / 关闭时统一暂停，回到前台时恢复被卸掉 src 的 iframe。
class MediaGuard {
  MediaGuard._();

  static final Map<int, ({Future<void> Function() pause, Future<void> Function() resume})>
      _entries = {};
  static int _next = 0;

  static int register({
    required Future<void> Function() pause,
    required Future<void> Function() resume,
  }) {
    final id = _next++;
    _entries[id] = (pause: pause, resume: resume);
    return id;
  }

  static void unregister(int? id) {
    if (id != null) _entries.remove(id);
  }

  static Future<void> pauseAll() async {
    for (final entry in _entries.values.toList()) {
      try {
        await entry.pause().timeout(const Duration(milliseconds: 700));
      } catch (_) {}
    }
  }

  static Future<void> resumeAll() async {
    for (final entry in _entries.values.toList()) {
      try {
        await entry.resume().timeout(const Duration(milliseconds: 700));
      } catch (_) {}
    }
  }
}
