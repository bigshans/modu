import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

/// 动效风格参考 Magpie：一套缓动、快速起步、柔和落定，时长短、位移小。
///
/// 数值取自 Magpie 的 motion 定义（`--ease`、`.pop`、菜单/弹窗、按压反馈等）。
abstract final class Motion {
  // ---- 缓动曲线 ----

  /// Magpie 的主缓动 `--ease`：快速起步、柔和落定，全应用交互、页面切换都用它。
  static const ease = Cubic(0.2, 0.8, 0.2, 1);

  /// Magpie 的 `IOS_EASE`：收尾更缓，用于收起/关闭。
  static const iosEase = Cubic(0.32, 0.72, 0, 1);

  /// 弹层 `.pop` 的展开：长而柔的落定，无回弹。
  static const popEase = Cubic(0.16, 1, 0.3, 1);

  /// `.pop` 收起。
  static const popOutEase = Cubic(0.4, 0, 0.7, 0.2);

  /// 菜单开合（进出同一条强 ease-out，不往回甩）。
  static const menuEase = Cubic(0.23, 1, 0.32, 1);

  /// CSS ease：hover 的颜色过渡。
  static const colorEase = Cubic(0.25, 0.1, 0.25, 1);

  /// 淡入（弹窗、弹层背景）。
  static const easeOut = Cubic(0, 0, 0.58, 1);

  /// 淡出。
  static const easeIn = Cubic(0.42, 0, 1, 1);

  /// 兼容旧引用
  static const curve = ease;
  static const curveIn = iosEase;

  /// 阻尼弹簧：response 0.42s、damping 0.8，峰值溢出约 1.5%，570ms 落定。
  static const spring = MagpieSpring();

  /// 滑动选中高亮用的弹簧：比弹窗 SPRING 更弹一点（响应 .36s、阻尼 .66，
  /// 过冲约 6.5%，落定 550ms）——先快速到位、再轻轻回弹落定，
  /// 让列表/侧栏/分段控件的选中块有清楚的弹簧手感。
  static const slideSpring = DampedSpringCurve(
    response: 0.36,
    dampingRatio: 0.66,
    settle: 0.55,
  );

  // ---- 时长 ----

  /// hover / 颜色过渡（Magpie：`background .12s, color .12s`）
  static const hover = Duration(milliseconds: 120);

  /// 按压反馈（按钮下沉回弹 .16s）
  static const press = Duration(milliseconds: 160);

  /// 菜单展开
  static const menu = Duration(milliseconds: 180);

  /// 菜单收起（退出比进入快）
  static const menuOut = Duration(milliseconds: 120);

  /// 行选中、普通状态切换
  static const row = Duration(milliseconds: 200);

  /// 页面进入（`view-in`：240ms 淡入 + 5px 上浮）
  static const normal = Duration(milliseconds: 240);

  /// 弹层 `.pop` 展开
  static const pop = Duration(milliseconds: 420);

  /// 弹窗弹簧总时长
  static const springDuration = Duration(milliseconds: 570);

  /// 滑动选中高亮的弹簧时长（配合 [slideSpring]）
  static const slideDuration = Duration(milliseconds: 550);

  static const fast = hover;
  static const slow = normal;
}

/// Magpie 的 `SPRING`：阻尼弹簧采样成 [Curve]（响应 .42s、阻尼 .8、570ms 落定）。
class MagpieSpring extends Curve {
  const MagpieSpring();

  static const List<double> _samples = [
    0, 0.0203, 0.0723, 0.1448, 0.2292, 0.3188, 0.4086, 0.4951, 0.576,
    0.6498, 0.7157, 0.7735, 0.8232, 0.8654, 0.9005, 0.9293, 0.9525, 0.9708,
    0.9849, 0.9956, 1.0033, 1.0087, 1.0122, 1.0142, 1.015, 1.0151, 1.0146,
    1.0136, 1.0124, 1.0111, 1.0097, 1.0084, 1.0071, 1.0059, 1.0049, 1.0039,
    1.0031, 1.0024, 1.0018, 1.0013, 1,
  ];

  @override
  double transformInternal(double t) {
    if (t <= 0) return 0;
    if (t >= 1) return 1;
    final n = _samples.length - 1;
    final pos = t * n;
    final i = pos.floor();
    return lerpDouble(_samples[i], _samples[i + 1], pos - i)!;
  }
}

/// 欠阻尼弹簧曲线：从 0 出发、零初速度，落到 1 并带可见过冲，
/// 末段收敛到 1（x(settle) 归一化，避免结尾跳一下）。
class DampedSpringCurve extends Curve {
  const DampedSpringCurve({
    required this.response,
    required this.dampingRatio,
    required this.settle,
  });

  /// 自然响应时间（秒），越小越快。
  final double response;

  /// 阻尼比，< 1 才会过冲回弹。
  final double dampingRatio;

  /// 落定总时长（秒）。
  final double settle;

  double _x(double t) {
    final w = 2 * math.pi / response;
    final wd = w * math.sqrt(1 - dampingRatio * dampingRatio);
    return 1 -
        math.exp(-dampingRatio * w * t) *
            (math.cos(wd * t) + (dampingRatio * w / wd) * math.sin(wd * t));
  }

  @override
  double transformInternal(double t) {
    if (t <= 0) return 0;
    if (t >= 1) return 1;
    return _x(t * settle) / _x(settle);
  }
}

/// 页面进入/压栈过渡：240ms，淡入 + 从下方 5px 归位（Magpie 的 `.view`）。
Widget softTransition(
  Animation<double> animation,
  Animation<double> secondaryAnimation,
  Widget child,
) {
  final curved = CurvedAnimation(
    parent: animation,
    curve: Motion.ease,
    reverseCurve: Motion.ease,
  );
  return AnimatedBuilder(
    animation: curved,
    child: child,
    builder: (context, child) {
      final v = curved.value.clamp(0.0, 1.0);
      return Opacity(
        opacity: v,
        child: Transform.translate(
          offset: Offset(0, 5 * (1 - v)),
          child: child,
        ),
      );
    },
  );
}

/// 给 Material 路由用的过渡 builder（`ThemeData.pageTransitionsTheme`）。
class SoftPageTransitionsBuilder extends PageTransitionsBuilder {
  const SoftPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => softTransition(animation, secondaryAnimation, child);
}

/// 应用内统一的压栈路由：240ms 进入 / 200ms 退出，淡入 + 5px 上浮。
PageRoute<T> moduPageRoute<T>({
  required WidgetBuilder builder,
  RouteSettings? settings,
  bool fullscreenDialog = false,
}) {
  return PageRouteBuilder<T>(
    settings: settings,
    fullscreenDialog: fullscreenDialog,
    transitionDuration: Motion.normal,
    reverseTransitionDuration: Motion.row,
    pageBuilder: (context, animation, secondaryAnimation) => builder(context),
    transitionsBuilder: (context, animation, secondaryAnimation, child) =>
        softTransition(animation, secondaryAnimation, child),
  );
}

/// 按下时轻微下沉、松手回弹（Magpie 的 `:active` 手感）：文字按钮 0.96、图标 0.9。
///
/// 用 [Listener] 不拦截手势，只旁听指针按下来做缩放动画。
class PressScale extends StatefulWidget {
  const PressScale({super.key, required this.child, this.scale = 0.96});

  final Widget child;
  final double scale;

  @override
  State<PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<PressScale> {
  bool _down = false;

  void _set(bool value) {
    if (_down == value) return;
    setState(() => _down = value);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: AnimatedScale(
        scale: _down ? widget.scale : 1,
        duration: Motion.press,
        curve: Motion.ease,
        child: widget.child,
      ),
    );
  }
}
