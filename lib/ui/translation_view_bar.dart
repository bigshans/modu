import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'forui_theme.dart';
import 'motion.dart';

/// 网页译文的显示方式；`hidden` = 译过了但先藏起来
enum WebTrView { hidden, bilingual, translated }

/// 网页顶部那一排「双语 / 仅译文 / 原文」。
///
/// 这三个是最常切的，摆在外面一眼就能点，不塞进二级菜单。
class TranslationViewBar extends StatelessWidget {
  const TranslationViewBar({
    super.key,
    required this.selected,
    required this.onChanged,
  });

  final WebTrView selected;
  final ValueChanged<WebTrView> onChanged;

  static const labels = <WebTrView, String>{
    WebTrView.bilingual: '双语',
    WebTrView.translated: '仅译文',
    WebTrView.hidden: '原文',
  };

  static const _height = 30.0;
  static const _radius = 15.0;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final shadowColor = Color(
      0xFF000000,
    ).withValues(alpha: p.brightness == Brightness.dark ? 0.32 : 0.08);
    final content = Padding(
      padding: const EdgeInsets.fromLTRB(0, 8, 0, 6),
      child: Center(
        child: SizedBox(
          width: 228,
          height: _height,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final seg = constraints.maxWidth / WebTrView.values.length;
              final index = WebTrView.values.indexOf(selected);
              return Stack(
              children: [
                // 灰底 track
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: p.surfaceAlt,
                      borderRadius: BorderRadius.circular(_radius),
                      border: Border.all(color: p.border),
                    ),
                  ),
                ),
                // 白色 thumb：切换选中项时弹簧滑到新位置（Magpie `.seg`）
                AnimatedPositioned(
                  duration: Motion.slideDuration,
                  curve: Motion.slideSpring,
                  left: index * seg + 3,
                  top: 2,
                  bottom: 2,
                  width: seg - 6,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: p.surface,
                      borderRadius: BorderRadius.circular(_radius - 2),
                      border: Border.all(color: p.border),
                      boxShadow: [
                        BoxShadow(
                          color: shadowColor,
                          blurRadius: 4,
                          offset: const Offset(0, 1),
                        ),
                      ],
                    ),
                  ),
                ),
                Positioned.fill(
                  child: Row(
                    children: [
                      for (final view in WebTrView.values)
                        Expanded(child: _segment(p, view)),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
      ),
    );
    // 正常应用里由 app.dart 的 FTheme 提供；单独在测试/嵌入场景使用时兜底一层。
    if (context.findAncestorWidgetOfExactType<FTheme>() != null) return content;
    return FTheme(data: buildForuiTheme(p), child: content);
  }

  Widget _segment(AppPalette p, WebTrView view) {
    final selected = this.selected == view;
    return PressScale(
      scale: 0.96,
      child: FTappable(
        behavior: HitTestBehavior.opaque,
        onPress: () => onChanged(view),
        style: FTappableStyle(motion: FTappableMotion.none),
        builder: (context, variants, child) {
          final hovered = variants.contains(FTappableVariant.hovered);
          final pressed = variants.contains(FTappableVariant.pressed);
          final overlay = pressed
              ? p.accent.withValues(alpha: 0.07)
              : hovered
              ? p.accent.withValues(alpha: 0.045)
              : const Color(0x00000000);
          return AnimatedContainer(
            duration: Motion.hover,
            curve: Motion.colorEase,
            height: _height,
            margin: const EdgeInsets.symmetric(horizontal: 3),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: overlay,
              borderRadius: BorderRadius.circular(_radius - 2),
            ),
            child: child,
          );
        },
        child: Text(
          labels[view]!,
          style: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: selected ? p.accent : p.muted,
          ),
        ),
      ),
    );
  }
}
