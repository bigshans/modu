import 'dart:ui' show Brightness, Color, Offset;

import 'package:flutter/animation.dart' show Interval;
import 'package:flutter/painting.dart' show BoxShadow;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/widgets.dart' show IconThemeData;
import 'package:forui/forui.dart';

import '../theme.dart';
import 'motion.dart';

/// 桌面与触控的判定：Android 按触控尺寸（44/48），桌面按紧凑尺寸。
bool get foruiTouch =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;

/// 把「墨读」现有 [AppPalette] 映射成 Forui 主题。
///
/// PoC 阶段与 Material 主题共存：没迁完的 Material 页面继续走
/// `buildTheme()`，Forui 控件走 [FTheme]。等全部迁完后再整页切到
/// `FTheme`/`FScaffold`，Material 只留兜底。
FThemeData buildForuiTheme(AppPalette p) {
  final isDark = p.brightness == Brightness.dark;
  final neutral = isDark ? FColors.neutralDark : FColors.neutralLight;
  final touch = foruiTouch;

  final colors = FColors(
    brightness: p.brightness,
    systemOverlayStyle: neutral.systemOverlayStyle,
    barrier: isDark ? const Color(0x99000000) : const Color(0x66000000),
    background: p.bg,
    foreground: p.text,
    primary: p.accent,
    // 深色模式下强调色是浅色，配深色文字才够对比度
    primaryForeground: isDark ? p.bg : const Color(0xFFFFFFFF),
    secondary: p.surfaceAlt,
    secondaryForeground: p.text,
    muted: p.surfaceAlt,
    mutedForeground: p.muted,
    destructive: neutral.destructive,
    destructiveForeground: neutral.destructiveForeground,
    error: neutral.error,
    errorForeground: neutral.errorForeground,
    card: p.surface,
    border: p.border,
  );

  // 中文字形靠 fallback：Windows 用微软雅黑 UI，其余平台走默认 Inter + 系统 CJK。
  final isWindows = defaultTargetPlatform == TargetPlatform.windows;
  final typeface = FTypeface.inherit(
    colors: colors,
    touch: touch,
    fontFamily: isWindows
        ? kWindowsUiFontFamily
        : FTypeface.defaultFontFamily,
    fontFamilyFallback: isWindows
        ? kWindowsUiFontFallback
        : const ['Noto Sans CJK SC', 'Noto Sans SC', 'PingFang SC'],
  );

  final typography = FTypography(display: typeface, body: typeface);
  final baseStyle = FStyle.inherit(
    colors: colors,
    typography: typography,
    touch: touch,
  );
  // 浮层阴影调轻一点：大范围、低透明度，显得轻而不是厚
  // 按压手感对齐 Magpie：160ms、主缓动、文字按钮缩到 0.96
  final style = FStyle(
    formFieldStyle: baseStyle.formFieldStyle,
    focusedOutlineStyle: baseStyle.focusedOutlineStyle,
    // FScaffold 会把 FStyle.iconStyle 作为整棵子树的 IconTheme，这里与
    // buildTheme() 的 iconTheme 对齐，避免未迁移的 Material Icon 变色变尺寸。
    // Forui 组件各自的图标样式仍由组件自己的 F*Style 决定。
    iconStyle: IconThemeData(color: p.muted, size: 20),
    sizes: baseStyle.sizes,
    tappableStyle: FTappableStyle(
      motion: FTappableMotion(
        bounceDownDuration: Motion.press,
        bounceUpDuration: Motion.press,
        bounceDownCurve: Motion.ease,
        bounceUpCurve: Motion.ease,
        bounceTween: const FImmutableTween<double>(begin: 1.0, end: 0.96),
      ),
    ),
    borderRadius: baseStyle.borderRadius,
    borderWidth: baseStyle.borderWidth,
    pagePadding: baseStyle.pagePadding,
    shadow: const [
      BoxShadow(color: Color(0x0F000000), offset: Offset(0, 6), blurRadius: 20),
    ],
    extensions: baseStyle.extensions,
  );

  // 弹窗动效对齐 Magpie：570ms 阻尼弹簧（0.94→1，微溢出）+ 前 240ms 淡入，
  // 关闭 260ms 用 IOS_EASE 收下去；遮罩在前约 250ms 内完成，不拖到 570ms。
  final baseDialog = FDialogStyle.inherit(
    style: style,
    colors: colors,
    typography: typography,
    hapticFeedback: const FHapticFeedback(),
    touch: touch,
  );
  final dialogStyle = FDialogStyle(
    decoration: baseDialog.decoration,
    titleTextStyle: baseDialog.titleTextStyle,
    bodyTextStyle: baseDialog.bodyTextStyle,
    slidePressHapticFeedback: baseDialog.slidePressHapticFeedback,
    backgroundFilter: baseDialog.backgroundFilter,
    insetPadding: baseDialog.insetPadding,
    motion: FDialogMotion(
      expandCurve: Motion.spring,
      collapseCurve: Motion.iosEase,
      fadeInCurve: const Interval(0, 0.42, curve: Motion.easeOut),
      fadeOutCurve: const Interval(0.2, 1, curve: Motion.easeIn),
      scaleTween: const FImmutableTween<double>(begin: 0.94, end: 1.0),
    ),
  );
  final dialogRouteStyle = FDialogRouteStyle(
    barrierFilter: (context, animation) => FDialogRouteStyle.defaultBarrierFilter(
      context,
      (animation / 0.45).clamp(0.0, 1.0),
    ),
    motion: const FDialogRouteMotion(
      entranceDuration: Motion.springDuration,
      exitDuration: Motion.normal,
      barrierCurve: Motion.easeOut,
    ),
  );

  return FThemeData(
    touch: touch,
    debugLabel: isDark ? 'Modu Dark' : 'Modu Light',
    colors: colors,
    typography: typography,
    style: style,
    dialogStyle: dialogStyle,
    dialogRouteStyle: dialogRouteStyle,
  );
}
