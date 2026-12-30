import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// 系统里装了哪些字体家族。桌面端问系统要，移动端拿不到（返回空）。
///
/// - Linux：fc-list（fontconfig），最准
/// - Windows：PowerShell 调 System.Drawing 的 InstalledFontCollection
/// - macOS：先试 fc-list（装了 Homebrew fontconfig 的话有），否则扫字体目录
class SystemFonts {
  static List<String>? _cache;
  static Future<List<String>>? _loading;

  /// 测试用：换掉真正的系统枚举
  @visibleForTesting
  static Future<List<String>> Function()? debugOverride;

  /// 结果缓存一份，切换字体时不用反复跑命令
  static Future<List<String>> list() {
    final override = debugOverride;
    if (override != null) return override();
    final cached = _cache;
    if (cached != null) return Future.value(cached);
    return _loading ??= _load().then((fonts) {
      _cache = fonts;
      _loading = null;
      return fonts;
    });
  }

  static Future<List<String>> _load() async {
    var names = <String>[];
    try {
      if (Platform.isLinux) {
        names = await _fcList();
      } else if (Platform.isWindows) {
        names = await _windowsFonts();
      } else if (Platform.isMacOS) {
        names = await _fcList();
        if (names.isEmpty) {
          names = _scanFontDirs([
            '/System/Library/Fonts',
            '/Library/Fonts',
            '${Platform.environment['HOME'] ?? ''}/Library/Fonts',
          ]);
        }
      }
    } catch (e) {
      debugPrint('[fonts] 读取系统字体失败：$e');
    }
    return _clean(names);
  }

  /// fc-list 的 `%{family}` 一个字体可能给多个家族名，用逗号分隔。
  /// 用 Process.start 而不是 Process.run：真出现卡死的 fc-list 能直接杀掉，
  /// 不至于让整个「选择字体」弹窗一直转圈。
  static Future<List<String>> _fcList() async {
    Process? proc;
    try {
      proc = await Process.start('fc-list', ['--format=%{family}\\n']);
      final output = proc.stdout.transform(utf8.decoder).join();
      final exitCode = await proc.exitCode.timeout(
        const Duration(seconds: 3),
        onTimeout: () {
          proc?.kill(ProcessSignal.sigkill);
          return -1;
        },
      );
      if (exitCode != 0) return const [];
      final text = await output.timeout(
        const Duration(seconds: 3),
        onTimeout: () => '',
      );
      return parseFcList(text);
    } catch (_) {
      return const [];
    } finally {
      proc?.kill();
    }
  }

  static Future<List<String>> _windowsFonts() async {
    final result = await Process.run(
      'powershell',
      [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r'Add-Type -AssemblyName System.Drawing; '
            r'(New-Object System.Drawing.Text.InstalledFontCollection).Families | '
            r'ForEach-Object { $_.Name }',
      ],
    ).timeout(const Duration(seconds: 10));
    if (result.exitCode != 0) return const [];
    return '${result.stdout}'.split(RegExp(r'\r?\n'));
  }

  static List<String> _scanFontDirs(List<String> dirs) {
    const exts = {'.ttf', '.otf', '.ttc'};
    final names = <String>[];
    for (final dir in dirs) {
      final d = Directory(dir);
      if (!d.existsSync()) continue;
      for (final entry in d.listSync(recursive: false)) {
        if (entry is! File) continue;
        final path = entry.path;
        final dot = path.lastIndexOf('.');
        if (dot < 0 || !exts.contains(path.substring(dot).toLowerCase())) continue;
        names.add(path.substring(path.lastIndexOf('/') + 1, dot));
      }
    }
    return names;
  }

  /// 给单测用：解析 fc-list 的输出
  @visibleForTesting
  static List<String> parseFcList(String raw) {
    final names = <String>[];
    for (final line in raw.split(RegExp(r'\r?\n'))) {
      for (final part in line.split(',')) {
        final name = part.trim();
        if (name.isNotEmpty) names.add(name);
      }
    }
    return _clean(names);
  }

  static List<String> _clean(List<String> raw) {
    final seen = <String>{};
    final out = <String>[];
    for (final name in raw) {
      final n = name.trim();
      if (n.isEmpty) continue;
      // 同一家族常有「Bold / Thin」这类变体名，统一保留原样但去重
      if (seen.add(n)) out.add(n);
    }
    out.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return out;
  }
}
