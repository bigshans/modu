import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// 移动端长按再拖，桌面端按住就拖（和订阅行一致）
bool get _useLongPressDrag => switch (defaultTargetPlatform) {
  TargetPlatform.android || TargetPlatform.iOS => true,
  _ => false,
};

/// 可拖拽的文件夹行。侧边栏和订阅管理页共用。
class DraggableFolder extends StatelessWidget {
  const DraggableFolder({
    super.key,
    required this.folder,
    required this.child,
  });

  final String folder;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final palette = AppColors.of(context);
    final feedback = FolderDragChip(palette: palette, name: folder);
    final dragging = Opacity(opacity: 0.35, child: child);

    if (_useLongPressDrag) {
      return LongPressDraggable<String>(
        data: folder,
        dragAnchorStrategy: pointerDragAnchorStrategy,
        // 文件夹行本身有长按菜单：拖动要抢在菜单之前起来，菜单改由行尾按钮打开
        delay: const Duration(milliseconds: 250),
        feedback: feedback,
        childWhenDragging: dragging,
        child: child,
      );
    }
    return Draggable<String>(
      data: folder,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: feedback,
      childWhenDragging: dragging,
      child: child,
    );
  }
}

/// 文件夹行的拖放目标：拖到目标上半部插到它前面，下半部插到它后面。
class FolderDropTarget extends StatefulWidget {
  const FolderDropTarget({
    super.key,
    required this.folder,
    required this.onDrop,
    required this.child,
  });

  final String folder;

  /// [after] 为 true 表示放到目标文件夹后面
  final void Function(String dragged, bool after) onDrop;
  final Widget child;

  @override
  State<FolderDropTarget> createState() => _FolderDropTargetState();
}

class _FolderDropTargetState extends State<FolderDropTarget> {
  final _boxKey = GlobalKey();
  bool _after = false;

  void _updateSide(Offset globalPosition) {
    final box = _boxKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final local = box.globalToLocal(globalPosition);
    final after = local.dy > box.size.height / 2;
    if (after != _after) setState(() => _after = after);
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return DragTarget<String>(
      onWillAcceptWithDetails: (details) {
        if (details.data == widget.folder) return false;
        _updateSide(details.offset);
        return true;
      },
      onMove: (details) => _updateSide(details.offset),
      onLeave: (_) {
        if (_after) setState(() => _after = false);
      },
      onAcceptWithDetails: (details) => widget.onDrop(details.data, _after),
      builder: (context, candidate, rejected) {
        final hovering = candidate.isNotEmpty;
        return Container(
          key: _boxKey,
          decoration: hovering
              ? BoxDecoration(
                  border: Border(
                    top: _after
                        ? BorderSide.none
                        : BorderSide(color: p.accent, width: 2),
                    bottom: _after
                        ? BorderSide(color: p.accent, width: 2)
                        : BorderSide.none,
                  ),
                )
              : null,
          child: widget.child,
        );
      },
    );
  }
}

/// 拖拽文件夹时跟着指针的小标签
class FolderDragChip extends StatelessWidget {
  const FolderDragChip({super.key, required this.palette, required this.name});

  final AppPalette palette;
  final String name;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: palette.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: palette.border),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.14),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.folder_outlined, size: 14, color: palette.muted),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 160),
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, color: palette.text),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
