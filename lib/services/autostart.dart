import 'dart:io';

import 'package:flutter/foundation.dart';

/// 开机自启动（Linux / Windows 桌面）。
///
/// - Linux：按 XDG 规范写 `~/.config/autostart/<appId>.desktop`（尊重 `$XDG_CONFIG_HOME`）。
/// - Windows：写当前用户注册表
///   `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` 下的 `MoDu` 值。
///
/// 「启动时最小化」打开时，启动命令多带一个 `--minimized`：桌面 runner 认这个参数，
/// 首帧不显示窗口，开机拉起时一次都不会闪；手动打开不带参，照常显示窗口。
class AutoStart {
  AutoStart._();

  static const argMinimized = '--minimized';

  static const appId = 'com.aerian.rss_reader';
  static const appName = '墨读RSS';

  /// Windows：当前用户的 Run 注册表键与值名
  static const windowsRunKey =
      r'HKCU\Software\Microsoft\Windows\CurrentVersion\Run';
  static const windowsRunValue = 'MoDu';

  /// Linux / Windows 有实现；其他平台（Android 等）没有
  static bool get supported => _isLinux || _isWindows;

  static bool get _isLinux => debugIsLinux ?? Platform.isLinux;
  static bool get _isWindows => debugIsWindows ?? Platform.isWindows;

  /// 测试用：伪造平台，别真的去查 / 写系统自启动项
  @visibleForTesting
  static bool? debugIsLinux;
  @visibleForTesting
  static bool? debugIsWindows;

  /// 测试用：换掉环境变量 / 可执行文件路径，别去动真实的用户目录
  @visibleForTesting
  static Map<String, String>? debugEnv;
  @visibleForTesting
  static String? debugExecutable;

  /// 测试用：替换执行 reg.exe 的过程
  @visibleForTesting
  static Future<ProcessResult> Function(String, List<String>)? debugRun;
  @visibleForTesting
  static ProcessResult Function(String, List<String>)? debugRunSync;

  static Future<ProcessResult> _run(String executable, List<String> args) =>
      debugRun != null
      ? debugRun!(executable, args)
      : Process.run(executable, args);

  static ProcessResult _runSync(String executable, List<String> args) =>
      debugRunSync != null
      ? debugRunSync!(executable, args)
      : Process.runSync(executable, args);

  static String get executable =>
      (debugExecutable ?? Platform.resolvedExecutable).trim();

  static Map<String, String> get _env => debugEnv ?? Platform.environment;

  /// 启动参数里有没有要求最小化启动（runner 也会看这个参数决定首帧不显示窗口）
  static bool wantsMinimized(List<String> args) => args.contains(argMinimized);

  /// 系统里现在有没有这条自启动项（以系统里的实际状态为准，用户在别处删掉就是关）
  static bool get isEnabled {
    if (_isWindows) return _windowsEnabled();
    if (!_isLinux) return false;
    final path = autostartPath();
    return path != null && File(path).existsSync();
  }

  /// `$XDG_CONFIG_HOME/autostart/<id>.desktop`，没设 XDG_CONFIG_HOME 就用 `~/.config`
  static String? autostartPath({Map<String, String>? env}) {
    final e = env ?? _env;
    final xdg = e['XDG_CONFIG_HOME']?.trim() ?? '';
    final home = e['HOME']?.trim() ?? '';
    final base = xdg.isNotEmpty ? xdg : (home.isNotEmpty ? '$home/.config' : '');
    if (base.isEmpty) return null;
    return '$base/autostart/$appId.desktop';
  }

  /// 按桌面入口规范给 Exec 参数加引号（含空白或 shell 特殊字符才加）
  static String quoteExec(String arg) {
    const special = ' \t\n\r"\'\\><~|&;\$*?#()`';
    final needQuote =
        arg.isEmpty || arg.split('').any(special.contains);
    if (!needQuote) return arg;
    final b = StringBuffer('"');
    for (final ch in arg.split('')) {
      // 按桌面入口规范只转义 " ` $ \ 这几个字符
      if ('"\\`\$'.contains(ch)) b.write('\\');
      b.write(ch);
    }
    b.write('"');
    return b.toString();
  }

  /// 生成的 .desktop 内容；`minimized` 为 true 时 Exec 多带一个 `--minimized`
  static String desktopEntry({
    required String executable,
    required bool minimized,
  }) {
    final exec = [
      quoteExec(executable),
      if (minimized) argMinimized,
    ].join(' ');
    return '[Desktop Entry]\n'
        'Type=Application\n'
        'Name=$appName\n'
        'Comment=$appName 开机自启动\n'
        'Exec=$exec\n'
        'Terminal=false\n'
        'X-GNOME-Autostart-enabled=true\n'
        'X-KDE-autostart-after=panel\n'
        'Hidden=false\n';
  }

  /// Windows Run 值里写的命令行：程序路径加双引号（路径常带空格），
  /// 最小化启动时在后面加 `--minimized`。
  static String windowsCommandLine({
    required String executable,
    required bool minimized,
  }) {
    final exe = executable.trim();
    final quoted = exe.startsWith('"') && exe.endsWith('"')
        ? exe
        : '"${exe.replaceAll('"', r'\"')}"';
    return minimized ? '$quoted $argMinimized' : quoted;
  }

  /// 打开 / 关闭开机自启动，并按「启动时最小化」决定要不要带 `--minimized`。
  /// 返回 null 表示成功，否则是给人看的错误说明。
  static Future<String?> apply({
    required bool enabled,
    required bool minimized,
  }) async {
    if (_isWindows) {
      return _applyWindows(enabled: enabled, minimized: minimized);
    }
    if (!_isLinux) return enabled ? '当前平台不支持开机自启动' : null;

    final path = autostartPath();
    if (path == null) {
      return enabled ? '找不到配置目录（HOME / XDG_CONFIG_HOME 未设置）' : null;
    }
    final file = File(path);

    try {
      if (enabled) {
        final exe = executable;
        if (exe.isEmpty) return '找不到程序路径';
        file.parent.createSync(recursive: true);
        file.writeAsStringSync(
          desktopEntry(executable: exe, minimized: minimized),
          flush: true,
        );
      } else if (file.existsSync()) {
        file.deleteSync();
      }
      return null;
    } catch (e) {
      debugPrint('[autostart] 写入失败：$e');
      return '写入自启动项失败：$e';
    }
  }

  /// 查注册表里有没有 Run 值（同步，设置页构建时要用）
  static bool _windowsEnabled() {
    try {
      final r = _runSync('reg', [
        'query',
        windowsRunKey,
        '/v',
        windowsRunValue,
      ]);
      if (r.exitCode != 0) return false;
      return '${r.stdout}'.contains(windowsRunValue);
    } catch (e) {
      debugPrint('[autostart] 查询 Windows 自启动项失败：$e');
      return false;
    }
  }

  static Future<String?> _applyWindows({
    required bool enabled,
    required bool minimized,
  }) async {
    try {
      if (enabled) {
        final exe = executable;
        if (exe.isEmpty) return '找不到程序路径';
        final cmd = windowsCommandLine(executable: exe, minimized: minimized);
        final r = await _run('reg', [
          'add',
          windowsRunKey,
          '/v',
          windowsRunValue,
          '/t',
          'REG_SZ',
          '/d',
          cmd,
          '/f',
        ]);
        if (r.exitCode != 0) {
          final msg = '${r.stderr}'.trim();
          return '写入自启动项失败${msg.isEmpty ? '' : '：$msg'}';
        }
      } else {
        // 值本来就不存在时不算失败
        if (!_windowsEnabled()) return null;
        final r = await _run('reg', [
          'delete',
          windowsRunKey,
          '/v',
          windowsRunValue,
          '/f',
        ]);
        if (r.exitCode != 0) {
          final msg = '${r.stderr}'.trim();
          return '删除自启动项失败${msg.isEmpty ? '' : '：$msg'}';
        }
      }
      return null;
    } catch (e) {
      debugPrint('[autostart] 写入 Windows 自启动项失败：$e');
      return '写入自启动项失败：$e';
    }
  }
}
