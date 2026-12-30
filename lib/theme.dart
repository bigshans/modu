import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';

import 'ui/motion.dart';

/// 黑白极简：无彩色相、纯明度分层、克制的分隔线、极少的装饰。
class AppPalette {
  const AppPalette({
    required this.bg,
    required this.surface,
    required this.surfaceAlt,
    required this.border,
    required this.text,
    required this.muted,
    required this.accent,
    required this.link,
    required this.brightness,
  });

  final Color bg;
  final Color surface;
  final Color surfaceAlt;
  final Color border;
  final Color text;
  final Color muted;
  final Color accent;
  final Color link;
  final Brightness brightness;

  /// 换成指定的主题色：不只是强调色，底色、卡片、边框、文字也一起
  /// 往主题色的色相偏一点，整套配起来才不会像硬塞进来的。
  /// 只换色相、亮度和饱和度不动，所以文字对比度还是原来那个级别；
  /// 强调色本身则按浅色压暗 / 深色提亮，保证在卡片上够 4.5:1。
  AppPalette withAccent(Color seed) {
    final hue = HSLColor.fromColor(seed).hue;
    // 只借用主题色的色相，亮度/饱和度沿用当前明暗模式原有那套
    Color tint(Color c) {
      final hsl = HSLColor.fromColor(c);
      if (hsl.saturation == 0) return c; // 纯白纯黑不用偏色
      return hsl.withHue(hue).toColor();
    }

    final nextBg = tint(bg);
    final nextSurface = tint(surface);
    final nextSurfaceAlt = tint(surfaceAlt);
    final accent = _ensureContrast(
      seed,
      nextSurface,
      darken: brightness == Brightness.light,
    );
    return AppPalette(
      bg: nextBg,
      surface: nextSurface,
      surfaceAlt: nextSurfaceAlt,
      border: tint(border),
      text: tint(text),
      muted: tint(muted),
      accent: accent,
      link: link,
      brightness: brightness,
    );
  }

  /// 两个颜色的对比度（WCAG 算法，1 ~ 21）
  static double contrastRatio(Color a, Color b) {
    final la = a.computeLuminance();
    final lb = b.computeLuminance();
    final hi = la > lb ? la : lb;
    final lo = la > lb ? lb : la;
    return (hi + 0.05) / (lo + 0.05);
  }

  static Color _ensureContrast(
    Color color,
    Color background, {
    required bool darken,
  }) {
    final hsl = HSLColor.fromColor(color);
    var out = color;
    var l = hsl.lightness;
    for (var i = 0; i < 60; i++) {
      if (contrastRatio(out, background) >= 4.5) break;
      l = (l + (darken ? -0.02 : 0.02)).clamp(0.0, 1.0);
      out = hsl.withLightness(l).toColor();
    }
    return out;
  }

  /// 浅色：接近纯白底 + 纯白卡片 + 黑色强调色，靠明度而不是色相分层。
  /// muted 与链接都压到 AA 以上对比度，色弱也能靠明度分辨。
  static const light = AppPalette(
    bg: Color(0xFFF7F7F7),
    surface: Color(0xFFFFFFFF),
    surfaceAlt: Color(0xFFF0F0F0),
    border: Color(0xFFE0E0E0),
    text: Color(0xFF0A0A0A),
    muted: Color(0xFF595959),
    accent: Color(0xFF171717),
    link: Color(0xFF2F6BA8),
    brightness: Brightness.light,
  );

  /// 深色：近黑底 + 深灰卡片 + 白色强调色。
  static const dark = AppPalette(
    bg: Color(0xFF0A0A0A),
    surface: Color(0xFF141414),
    surfaceAlt: Color(0xFF1F1F1F),
    border: Color(0xFF2E2E2E),
    text: Color(0xFFF5F5F5),
    muted: Color(0xFFA3A3A3),
    accent: Color(0xFFE5E5E5),
    link: Color(0xFF8FB8E8),
    brightness: Brightness.dark,
  );
}

/// 按明暗模式和用户选的主题色给出调色板；没选过就返回内置那套。
AppPalette paletteWithAccent(Brightness brightness, Color? seed) {
  final base = brightness == Brightness.dark
      ? AppPalette.dark
      : AppPalette.light;
  return seed == null ? base : base.withAccent(seed);
}

/// 解析 `#RRGGBB` / `#RGB` / `RRGGBB` 这种色值，解析不了返回 null
Color? parseAccentColor(String? raw) {
  if (raw == null) return null;
  var s = raw.trim();
  if (s.startsWith('#')) s = s.substring(1);
  if (s.length == 3) {
    s = '${s[0]}${s[0]}${s[1]}${s[1]}${s[2]}${s[2]}';
  }
  if (s.length != 6) return null;
  final v = int.tryParse(s, radix: 16);
  if (v == null) return null;
  return Color(0xFF000000 | v);
}

/// 颜色转成 `#RRGGBB`（大写，不带透明度）
String formatHexColor(Color color) {
  final rgb = color.toARGB32() & 0xFFFFFF;
  return '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
}

class AppColors extends InheritedWidget {
  const AppColors({super.key, required this.palette, required super.child});
  final AppPalette palette;

  static AppPalette of(BuildContext context) {
    final inherited = context.dependOnInheritedWidgetOfExactType<AppColors>()?.palette;
    if (inherited != null) return inherited;
    return Theme.of(context).brightness == Brightness.dark ? AppPalette.dark : AppPalette.light;
  }

  @override
  bool updateShouldNotify(AppColors old) => old.palette != palette;
}

/// 内置的阅读衬线字体（assets/fonts/NotoSerifSC-*.ttf，pubspec 里注册为 ModuSerif）。
///
/// 只有 GB2312 常用字 + 标点 + 拉丁字符，缺的罕用字由后备字体补。
const kModuSerifFamily = 'ModuSerif';

/// Windows 的界面默认字体回退是宋体（SimSun），很难看；
/// Windows 桌面统一用微软雅黑 UI。
const kWindowsUiFontFamily = 'Microsoft YaHei UI';
const kWindowsUiFontFallback = <String>[
  'Microsoft YaHei',
  'Segoe UI',
  'Noto Sans SC',
  'Noto Sans CJK SC',
  'PingFang SC',
];

/// 正文字体。默认衬线：优先用内置的 Noto Serif SC，
/// 缺字时再找系统里的 Noto Serif CJK / 思源宋体 / 宋体，不会出现豆腐块。
enum ReaderFont {
  serif('衬线', kModuSerifFamily, [
    'Noto Serif CJK SC', 'Noto Serif SC', 'Source Han Serif SC',
    'Songti SC', 'SimSun', 'Georgia',
  ]),
  sans('无衬线', 'Noto Sans CJK SC', [
    'Noto Sans SC', 'Source Han Sans SC', '思源黑体', 'PingFang SC', '苹方-简',
    'Microsoft YaHei UI', 'Microsoft YaHei', '微软雅黑', 'Segoe UI',
    'Helvetica Neue', 'Arial',
  ]),
  kai('楷体', 'LXGW WenKai', [
    '霞鹜文楷', 'Kaiti SC', 'KaiTi', '楷体', 'STKaiti', kModuSerifFamily,
    'Noto Serif CJK SC', 'Noto Serif SC',
  ]),
  system('系统', null, []),
  custom('自定义', kModuSerifFamily, [
    'Noto Serif CJK SC', 'Noto Serif SC', 'Source Han Serif SC',
    'Songti SC', 'SimSun', 'LXGW WenKai', '霞鹜文楷', 'Georgia',
  ]);

  const ReaderFont(this.label, this.family, this.fallback);
  final String label;
  final String? family;
  final List<String> fallback;

  FontSpec get spec => FontSpec(family, fallback);

  static ReaderFont fromName(String? name) =>
      ReaderFont.values.firstWhere((f) => f.name == name, orElse: () => ReaderFont.serif);
}

/// 正文最终使用的字族
@immutable
class FontSpec {
  const FontSpec(this.family, this.fallback);
  final String? family;
  final List<String> fallback;
}

/// 兼容旧引用
const kSerifFallback = <String>[
  kModuSerifFamily,
  'Noto Serif CJK SC',
  'Noto Serif SC',
  'LXGW WenKai',
  'Source Han Serif SC',
  'Songti SC',
  'SimSun',
  'Georgia',
];

ThemeData buildTheme(AppPalette p) {
  // Windows 上 Flutter 的中文字体回退是宋体（SimSun），界面很难看：
  // 统一换成微软雅黑 UI。其他平台保持 Flutter 默认（Linux 是 Roboto +
  // Noto Sans CJK，Android 是 Roboto + 系统中文字体）。
  final isWindows = defaultTargetPlatform == TargetPlatform.windows;
  final base = ThemeData(
    useMaterial3: true,
    brightness: p.brightness,
    fontFamily: isWindows ? kWindowsUiFontFamily : null,
    fontFamilyFallback: isWindows ? kWindowsUiFontFallback : null,
    scaffoldBackgroundColor: p.bg,
    canvasColor: p.bg,
    colorScheme: ColorScheme.fromSeed(
      seedColor: p.accent,
      brightness: p.brightness,
      surface: p.surface,
    ).copyWith(
      primary: p.accent,
      onPrimary: p.brightness == Brightness.dark ? p.bg : Colors.white,
      surface: p.surface,
      onSurface: p.text,
      outline: p.border,
    ),
    dividerTheme: DividerThemeData(color: p.border, thickness: 1, space: 1),
    // 轻量反馈：不要 Material 的涟漪扩散，只留主题色淡淡的 hover / 按下底色
    splashFactory: NoSplash.splashFactory,
    splashColor: Colors.transparent,
    highlightColor: p.accent.withValues(alpha: 0.07),
    hoverColor: p.accent.withValues(alpha: 0.045),
    focusColor: p.accent.withValues(alpha: 0.08),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: SoftPageTransitionsBuilder(),
        TargetPlatform.iOS: SoftPageTransitionsBuilder(),
        TargetPlatform.linux: SoftPageTransitionsBuilder(),
        TargetPlatform.macOS: SoftPageTransitionsBuilder(),
        TargetPlatform.windows: SoftPageTransitionsBuilder(),
        TargetPlatform.fuchsia: SoftPageTransitionsBuilder(),
      },
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: p.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: p.border),
      ),
    ),
  );

  return base.copyWith(
    textTheme: base.textTheme.apply(bodyColor: p.text, displayColor: p.text),
    iconTheme: IconThemeData(color: p.muted, size: 20),
    // 开关跟着黑白配色走：关是灰轨道，开是强调色
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return Colors.white;
        return p.brightness == Brightness.dark ? p.muted : p.surface;
      }),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return p.accent;
        return p.brightness == Brightness.dark ? p.surfaceAlt : p.border;
      }),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      overlayColor: WidgetStatePropertyAll(p.accent.withValues(alpha: 0.08)),
    ),
    // 按钮/图标按钮按下时也别用 onSurface 的灰，统一走主题色
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        overlayColor: WidgetStatePropertyAll(p.accent.withValues(alpha: 0.08)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(
        overlayColor: WidgetStatePropertyAll(p.accent.withValues(alpha: 0.08)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: ButtonStyle(
        overlayColor: WidgetStatePropertyAll(p.accent.withValues(alpha: 0.08)),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: p.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: p.border),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.surfaceAlt,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: p.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: p.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: p.accent, width: 1.5),
      ),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(color: p.surfaceAlt, borderRadius: BorderRadius.circular(6)),
      textStyle: TextStyle(color: p.text, fontSize: 12),
    ),
  );
}
