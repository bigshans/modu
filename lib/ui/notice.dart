import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'motion.dart';

/// 根 Navigator：提示浮层插在它上面，不依赖具体页面
final rootNavigatorKey = GlobalKey<NavigatorState>();

/// 当前挂在屏幕上的提示（同时只留一条）
final _toasts = <OverlayEntry>[];

/// 统一的操作反馈。
///
/// 都是纯提示、不接收点击，所以不放在屏幕底下——阅读时下一行就在那儿，
/// 底部弹一条会直接糊住正在读的内容。改成窗口顶部居中的小浮层，
/// 桌面端和移动端同一套；只有拿不到 overlay（极端场景）才退回 SnackBar。
void showNotice(
  BuildContext context,
  String message, {
  bool error = false,
  Duration duration = const Duration(seconds: 3),
}) {
  if (_showToast(message, error: error, duration: duration, context: context)) {
    return;
  }
  ScaffoldMessenger.maybeOf(context)
      ?.showSnackBar(_snack(message, error: error, duration: duration));
}

/// 手头只有 ScaffoldMessenger 时用（弹窗已经关掉、context 失效的场景）
void showNoticeFrom(
  ScaffoldMessengerState? messenger,
  String message, {
  bool error = false,
  Duration duration = const Duration(seconds: 3),
}) {
  if (_showToast(message, error: error, duration: duration)) return;
  messenger?.showSnackBar(_snack(message, error: error, duration: duration));
}

SnackBar _snack(
  String message, {
  required bool error,
  required Duration duration,
}) {
  return SnackBar(
    content: Text(message, style: const TextStyle(fontSize: 13)),
    duration: duration,
    behavior: SnackBarBehavior.floating,
  );
}

/// 返回是否真的弹出了浮层；没有 overlay 时返回 false 走 SnackBar 兜底。
bool _showToast(
  String message, {
  required bool error,
  required Duration duration,
  BuildContext? context,
}) {
  // 优先用根 Navigator 的 overlay；FScaffold 页面或测试里没挂 rootNavigatorKey 时，
  // 再从调用处 context 找 root overlay，免得退化成没有 Scaffold 可挂的 SnackBar。
  final overlay =
      rootNavigatorKey.currentState?.overlay ??
      (context == null ? null : Overlay.maybeOf(context, rootOverlay: true));
  if (overlay == null) return false;

  // 同时只留一条：新的来了把旧的收掉，免得叠成一摞
  for (final old in _toasts) {
    old.remove();
  }
  _toasts.clear();

  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (context) => Positioned(
      top: MediaQuery.paddingOf(context).top + 12,
      left: 16,
      right: 16,
      child: Center(
        child: _Toast(
          message: message,
          error: error,
          hold: duration,
          onDone: () {
            if (_toasts.remove(entry)) entry.remove();
          },
        ),
      ),
    ),
  );
  _toasts.add(entry);
  overlay.insert(entry);
  return true;
}

class _Toast extends StatefulWidget {
  const _Toast({
    required this.message,
    required this.error,
    required this.hold,
    required this.onDone,
  });

  final String message;
  final bool error;
  final Duration hold;
  final VoidCallback onDone;

  @override
  State<_Toast> createState() => _ToastState();
}

class _ToastState extends State<_Toast> with SingleTickerProviderStateMixin {
  // Magpie 浮层：240ms 淡入上浮，退出 120ms 淡出
  static const _enter = Motion.normal;
  static const _exit = Motion.menuOut;
  static double _weight(Duration d) =>
      d.inMilliseconds <= 0 ? 1 : d.inMilliseconds.toDouble();

  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: _enter + widget.hold + _exit,
  );

  late final Animation<double> _opacity = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween(
        begin: 0.0,
        end: 1.0,
      ).chain(CurveTween(curve: Motion.easeOut)),
      weight: _weight(_enter),
    ),
    TweenSequenceItem(tween: ConstantTween(1), weight: _weight(widget.hold)),
    TweenSequenceItem(
      tween: Tween(
        begin: 1.0,
        end: 0.0,
      ).chain(CurveTween(curve: Motion.easeIn)),
      weight: _weight(_exit),
    ),
  ]).animate(_controller);

  // 从下方 8px 处上浮归位
  late final Animation<double> _rise = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween(
        begin: 8.0,
        end: 0.0,
      ).chain(CurveTween(curve: Motion.easeOut)),
      weight: _weight(_enter),
    ),
    TweenSequenceItem(tween: ConstantTween(0), weight: _weight(widget.hold)),
    TweenSequenceItem(tween: ConstantTween(0), weight: _weight(_exit)),
  ]).animate(_controller);

  @override
  void initState() {
    super.initState();
    _controller.forward().whenComplete(widget.onDone);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final style = FTheme.of(context).style;
    return IgnorePointer(
      child: FadeTransition(
        opacity: _opacity,
        child: AnimatedBuilder(
          animation: _rise,
          builder: (context, child) =>
              Transform.translate(offset: Offset(0, _rise.value), child: child),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: p.surface,
                borderRadius: style.borderRadius.md,
                border: Border.all(color: p.border),
                boxShadow: style.shadow,
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 14, 10),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      widget.error
                          ? Icons.error_outline_rounded
                          : Icons.check_circle_outline_rounded,
                      size: 15,
                      color: widget.error ? p.accent : p.muted,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        widget.message,
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.4,
                          color: p.text,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 供测试重置
@visibleForTesting
void clearToasts() {
  for (final entry in _toasts) {
    entry.remove();
  }
  _toasts.clear();
}
