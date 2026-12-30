import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart'
    show KeyDownEvent, KeyEvent, KeyRepeatEvent, LogicalKeyboardKey;
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'motion.dart';

/// 一个菜单项。桌面端右键弹菜单、移动端长按弹底部面板，内容共用这一份。
class MenuEntry {
  const MenuEntry({
    required this.label,
    required this.onTap,
    this.icon,
    this.hint,
    this.danger = false,
  });

  final String label;
  final String? hint;
  final IconData? icon;
  final bool danger;
  final VoidCallback onTap;
}

/// 桌面端（Linux / macOS / Windows）用右键菜单，别的地方还是底部面板
bool get preferDesktopMenus =>
    !kIsWeb &&
    switch (defaultTargetPlatform) {
      TargetPlatform.linux ||
      TargetPlatform.macOS ||
      TargetPlatform.windows => true,
      _ => false,
    };

/// 在鼠标位置弹菜单
Future<void> showContextMenu(
  BuildContext context,
  Offset globalPosition,
  List<MenuEntry> entries,
) async {
  if (entries.isEmpty) return;
  final navigator = Navigator.maybeOf(context);
  if (navigator == null) return;
  final previousFocus = FocusManager.instance.primaryFocus;
  final index = await navigator.push<int>(
    _MenuRoute(
      anchor: globalPosition,
      entries: entries,
      palette: AppColors.of(context),
      style: FTheme.of(context).style,
    ),
  );
  // 路由关闭后把焦点还给打开前的节点（HomePage 列表的 vim 快捷键靠它）
  _restoreFocus(previousFocus);
  if (index == null) return;
  entries[index].onTap();
}

/// 移动端的底部面板，条目和桌面菜单一致
Future<void> showActionSheet(
  BuildContext context,
  List<MenuEntry> entries, {
  String? title,
}) async {
  if (entries.isEmpty) return;
  final navigator = Navigator.maybeOf(context);
  if (navigator == null) return;
  final palette = AppColors.of(context);
  final theme = FTheme.of(context);
  final previousFocus = FocusManager.instance.primaryFocus;
  final index = await navigator.push<int>(
    _ActionSheetRoute(
      entries: entries,
      title: title,
      palette: palette,
      radius: BorderRadius.vertical(top: theme.style.borderRadius.lg.topLeft),
      sheetBarrierColor: theme.colors.barrier,
    ),
  );
  _restoreFocus(previousFocus);
  if (index == null) return;
  entries[index].onTap();
}

void _restoreFocus(FocusNode? node) {
  if (node == null || node.context == null || !node.canRequestFocus) return;
  node.requestFocus();
}

/// 桌面右键菜单：正式的 PopupRoute，返回键 / Escape / 点外面都会关，
/// 路由销毁时浮层自动清理，pop 时 future 立即完成。
class _MenuRoute extends PopupRoute<int> {
  _MenuRoute({
    required this.anchor,
    required this.entries,
    required this.palette,
    required this.style,
  });

  final Offset anchor;
  final List<MenuEntry> entries;
  final AppPalette palette;
  final FStyle style;

  @override
  Duration get transitionDuration => Motion.menu;

  @override
  Duration get reverseTransitionDuration => Motion.menuOut;

  @override
  bool get barrierDismissible => true;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => '关闭菜单';

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return _ContextMenu(
      animation: animation,
      anchor: anchor,
      entries: entries,
      palette: palette,
      style: style,
      onSelected: (index) => navigator?.pop(index),
      onDismiss: () {
        navigator?.maybePop();
      },
    );
  }
}

class _ContextMenu extends StatefulWidget {
  const _ContextMenu({
    required this.animation,
    required this.anchor,
    required this.entries,
    required this.palette,
    required this.style,
    required this.onSelected,
    required this.onDismiss,
  });

  final Animation<double> animation;
  final Offset anchor;
  final List<MenuEntry> entries;
  final AppPalette palette;
  final FStyle style;
  final ValueChanged<int> onSelected;
  final VoidCallback onDismiss;

  @override
  State<_ContextMenu> createState() => _ContextMenuState();
}

class _ContextMenuState extends State<_ContextMenu> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'ContextMenu');
  int? _highlighted;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  void _setHighlight(int index, {required bool active}) {
    if (active) {
      if (_highlighted != index) setState(() => _highlighted = index);
    } else if (_highlighted == index) {
      setState(() => _highlighted = null);
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final count = widget.entries.length;
    if (key == LogicalKeyboardKey.escape) {
      widget.onDismiss();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowUp) {
      setState(() {
        if (_highlighted == null) {
          _highlighted = key == LogicalKeyboardKey.arrowDown ? 0 : count - 1;
        } else if (key == LogicalKeyboardKey.arrowDown) {
          _highlighted = (_highlighted! + 1) % count;
        } else {
          _highlighted = (_highlighted! - 1 + count) % count;
        }
      });
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final index = _highlighted;
      if (index != null) {
        widget.onSelected(index);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final style = widget.style;
    final radius = style.borderRadius.md;
    final curve = widget.animation.drive(CurveTween(curve: Motion.menuEase));

    final menu = ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 200, maxWidth: 280),
      child: Focus(
        focusNode: _focusNode,
        onKeyEvent: _onKey,
        child: FadeTransition(
          opacity: curve,
          child: ScaleTransition(
            // Magpie 菜单：轻微缩放 + 淡入，贴着指针展开
            scale: widget.animation.drive(
              Tween(
                begin: 0.96,
                end: 1.0,
              ).chain(CurveTween(curve: Motion.menuEase)),
            ),
            alignment: Alignment.topLeft,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: palette.surface,
                borderRadius: radius,
                border: Border.all(color: palette.border),
                boxShadow: style.shadow,
              ),
              child: ClipRRect(
                borderRadius: radius,
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < widget.entries.length; i++)
                        _ContextMenuRow(
                          entry: widget.entries[i],
                          palette: palette,
                          highlighted: _highlighted == i,
                          radius: style.borderRadius.xs,
                          onHover: (hovered) =>
                              _setHighlight(i, active: hovered),
                          onTap: () => widget.onSelected(i),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    return SizedBox.expand(
      child: CustomSingleChildLayout(
        delegate: _MenuPositionDelegate(anchor: widget.anchor, margin: 8),
        child: menu,
      ),
    );
  }
}

/// 把菜单贴着指针放，超出屏幕就往回挪
class _MenuPositionDelegate extends SingleChildLayoutDelegate {
  const _MenuPositionDelegate({required this.anchor, required this.margin});

  final Offset anchor;
  final double margin;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        maxWidth: constraints.maxWidth,
        maxHeight: constraints.maxHeight,
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    var x = anchor.dx;
    var y = anchor.dy;
    if (x + childSize.width > size.width - margin) {
      x = anchor.dx - childSize.width;
    }
    if (y + childSize.height > size.height - margin) {
      y = anchor.dy - childSize.height;
    }
    x = x.clamp(
      margin,
      math.max(margin, size.width - margin - childSize.width),
    );
    y = y.clamp(
      margin,
      math.max(margin, size.height - margin - childSize.height),
    );
    return Offset(x, y);
  }

  @override
  bool shouldRelayout(covariant _MenuPositionDelegate old) =>
      anchor != old.anchor || margin != old.margin;
}

class _ContextMenuRow extends StatelessWidget {
  const _ContextMenuRow({
    required this.entry,
    required this.palette,
    required this.highlighted,
    required this.radius,
    required this.onHover,
    required this.onTap,
  });

  final MenuEntry entry;
  final AppPalette palette;
  final bool highlighted;
  final BorderRadius radius;
  final ValueChanged<bool> onHover;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = entry.danger ? palette.accent : palette.text;
    final iconColor = entry.danger ? palette.accent : palette.muted;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => onHover(true),
      onExit: (_) => onHover(false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: Motion.hover,
          curve: Motion.colorEase,
          height: 38,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: highlighted
                ? palette.accent.withValues(alpha: 0.07)
                : Colors.transparent,
            borderRadius: radius,
          ),
          child: Row(
            children: [
              if (entry.icon != null) ...[
                Icon(entry.icon, size: 16, color: iconColor),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Text(
                  entry.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: color),
                ),
              ),
              if (entry.hint != null)
                Padding(
                  padding: const EdgeInsets.only(left: 12),
                  child: Text(
                    entry.hint!,
                    style: TextStyle(fontSize: 11, color: palette.muted),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 底部面板：正式的 PopupRoute，返回键 / 点遮罩关闭，路由销毁自动清理，
/// pop 时 future 立即完成。
class _ActionSheetRoute extends PopupRoute<int> {
  _ActionSheetRoute({
    required this.entries,
    required this.title,
    required this.palette,
    required this.radius,
    required this.sheetBarrierColor,
  });

  final List<MenuEntry> entries;
  final String? title;
  final AppPalette palette;
  final BorderRadius radius;
  final Color sheetBarrierColor;

  @override
  Duration get transitionDuration => Motion.pop;

  @override
  Duration get reverseTransitionDuration => Motion.row;

  @override
  bool get barrierDismissible => true;

  @override
  Color? get barrierColor => sheetBarrierColor;

  @override
  String? get barrierLabel => '关闭面板';

  @override
  Curve get barrierCurve => Motion.easeOut;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final maxHeight = MediaQuery.sizeOf(context).height * 9 / 16;
    return SizedBox.expand(
      child: AnimatedBuilder(
        animation: animation,
        builder: (context, child) {
          // Magpie 弹层：.pop 420ms 展开，收起走 popOutEase 更快收下去
          final t = animation.status == AnimationStatus.reverse
              ? Motion.popOutEase.transform(animation.value)
              : Motion.popEase.transform(animation.value);
          return FractionalTranslation(
            translation: Offset(0, 1 - t),
            child: child,
          );
        },
        child: Align(
          alignment: Alignment.bottomCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: SizedBox(
              width: double.infinity,
              child: _ActionSheet(
                entries: entries,
                title: title,
                palette: palette,
                radius: radius,
                onSelect: (index) => navigator?.pop(index),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ActionSheet extends StatelessWidget {
  const _ActionSheet({
    required this.entries,
    required this.title,
    required this.palette,
    required this.radius,
    required this.onSelect,
  });

  final List<MenuEntry> entries;
  final String? title;
  final AppPalette palette;
  final BorderRadius radius;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return SafeArea(
      top: false,
      child: ClipRRect(
        borderRadius: radius,
        child: ColoredBox(
          color: p.surface,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (title != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                  child: Text(
                    title!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: p.muted),
                  ),
                ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < entries.length; i++)
                        _SheetMenuRow(
                          entry: entries[i],
                          palette: p,
                          onTap: () => onSelect(i),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SheetMenuRow extends StatefulWidget {
  const _SheetMenuRow({
    required this.entry,
    required this.palette,
    required this.onTap,
  });

  final MenuEntry entry;
  final AppPalette palette;
  final VoidCallback onTap;

  @override
  State<_SheetMenuRow> createState() => _SheetMenuRowState();
}

class _SheetMenuRowState extends State<_SheetMenuRow> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final p = widget.palette;
    final color = entry.danger ? p.accent : p.text;
    final iconColor = entry.danger ? p.accent : p.muted;
    final active = _hovered || _pressed;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: Motion.hover,
          curve: Motion.colorEase,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: active
                ? p.accent.withValues(alpha: 0.07)
                : Colors.transparent,
          ),
          child: Row(
            children: [
              if (entry.icon != null) ...[
                Icon(entry.icon, size: 20, color: iconColor),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      entry.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 14, color: color),
                    ),
                    if (entry.hint != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        entry.hint!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: p.muted),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 桌面用菜单、移动端用面板；[globalPosition] 为空时一律走面板
Future<void> showMenuOrSheet(
  BuildContext context,
  Offset? globalPosition,
  List<MenuEntry> entries, {
  String? sheetTitle,
}) {
  if (preferDesktopMenus && globalPosition != null) {
    return showContextMenu(context, globalPosition, entries);
  }
  return showActionSheet(context, entries, title: sheetTitle);
}
