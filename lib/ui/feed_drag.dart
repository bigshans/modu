import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../theme.dart';
import 'format.dart';

/// 订阅行能不能拖：桌面端按住就拖，移动端长按再拖（不抢列表滚动和点击）。
bool get _useLongPressDrag => switch (defaultTargetPlatform) {
  TargetPlatform.android || TargetPlatform.iOS => true,
  _ => false,
};

/// 可拖拽的订阅行。侧边栏和订阅管理页共用。
class DraggableFeed extends StatelessWidget {
  const DraggableFeed({
    super.key,
    required this.feed,
    required this.child,
    this.enabled = true,
  });

  final Feed feed;
  final Widget child;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    final palette = AppColors.of(context);
    final feedback = FeedDragChip(palette: palette, feed: feed);
    final dragging = Opacity(opacity: 0.35, child: child);

    if (_useLongPressDrag) {
      return LongPressDraggable<int>(
        data: feed.id,
        feedback: feedback,
        childWhenDragging: dragging,
        child: child,
      );
    }
    return Draggable<int>(
      data: feed.id,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: feedback,
      childWhenDragging: dragging,
      child: child,
    );
  }
}

/// 订阅行的拖放目标：拖到这一行上就插到它前面，悬停时出现一条插入线。
class FeedDropTarget extends StatelessWidget {
  const FeedDropTarget({
    super.key,
    required this.feedId,
    required this.onDrop,
    required this.child,
  });

  final int feedId;
  final void Function(int draggedId) onDrop;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return DragTarget<int>(
      onWillAcceptWithDetails: (details) => details.data != feedId,
      onAcceptWithDetails: (details) => onDrop(details.data),
      builder: (context, candidate, rejected) {
        final hovering = candidate.isNotEmpty;
        return Container(
          decoration: hovering
              ? BoxDecoration(
                  border: Border(top: BorderSide(color: p.accent, width: 2)),
                )
              : null,
          child: child,
        );
      },
    );
  }
}

/// 拖拽时跟着鼠标的小标签
class FeedDragChip extends StatelessWidget {
  const FeedDragChip({super.key, required this.palette, required this.feed});

  final AppPalette palette;
  final Feed feed;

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
            FeedAvatar(url: feed.iconUrl, title: feed.title, siteUrl: feed.siteUrl, size: 14),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 160),
              child: Text(
                feed.title,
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
