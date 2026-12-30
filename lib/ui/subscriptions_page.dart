import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/models.dart';
import '../state/providers.dart';
import '../theme.dart';
import 'add_feed_dialog.dart';
import 'app_menu.dart';
import 'format.dart';
import 'edit_feed_dialog.dart';
import 'feed_drag.dart';
import 'folder_actions.dart';
import 'folder_drag.dart';
import 'lan_sync_page.dart';
import 'notice.dart';
import 'opml_actions.dart';
import 'motion.dart';

void openSubscriptions(BuildContext context) {
  Navigator.of(context, rootNavigator: true).push(
    moduPageRoute(builder: (_) => const SubscriptionsPage()),
  );
}

/// 订阅管理：一屏看到所有源，直接更新 / 换文件夹 / 退订，不用再长按找菜单
class SubscriptionsPage extends ConsumerStatefulWidget {
  const SubscriptionsPage({super.key});

  @override
  ConsumerState<SubscriptionsPage> createState() => _SubscriptionsPageState();
}

class _SubscriptionsPageState extends ConsumerState<SubscriptionsPage> {
  /// 正在单独更新的订阅 id
  final _busy = <int>{};

  /// 收起来的文件夹（文件树默认全展开）
  final _collapsed = <String>{};

  Future<void> _refresh(Feed f) async {
    setState(() => _busy.add(f.id));
    List<int> freshIds = const [];
    try {
      freshIds = (await ref.read(feedServiceProvider).refresh(f)).addedIds;
    } catch (_) {}
    if (!mounted) return;
    setState(() => _busy.remove(f.id));
    ref.read(feedsProvider.notifier).reload();
    ref.read(articlesProvider.notifier).reload();
    if (freshIds.isNotEmpty) {
      unawaited(ref.read(listTranslatorProvider.notifier).translate(freshIds));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final feeds = ref.watch(feedsProvider);
    final sync = ref.watch(syncProvider);

    // 文件树：顶层是文件夹（+ 未分类），子项是订阅
    final grouped = <String, List<Feed>>{};
    final unclassified = <Feed>[];
    for (final f in feeds) {
      final folder = f.folder;
      if (folder == null || folder.isEmpty) {
        unclassified.add(f);
      } else {
        grouped.putIfAbsent(folder, () => []).add(f);
      }
    }
    final ordered = ref.read(dbProvider).folderNames();
    final names = <String>[
      ...ordered,
      for (final key in grouped.keys)
        if (!ordered.contains(key)) key,
    ];

    // 手机上「全部更新」只留图标：标题 + 刷新 + 添加 + 菜单已经占满一栏了
    final compact = MediaQuery.sizeOf(context).width < 600;
    final syncing = sync.showProgress
        ? const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 1.8),
          )
        : Icon(Icons.sync_rounded, size: compact ? 20 : 16);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          '订阅管理 · ${feeds.length} 个',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        backgroundColor: p.bg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        actions: [
          if (compact)
            IconButton(
              tooltip: '全部更新',
              onPressed: sync.refreshing
                  ? null
                  : () => ref.read(syncProvider.notifier).refreshScope(),
              icon: syncing,
            )
          else
            TextButton.icon(
              onPressed: sync.refreshing
                  ? null
                  : () => ref.read(syncProvider.notifier).refreshScope(),
              icon: syncing,
              label: const Text('全部更新', style: TextStyle(fontSize: 13)),
            ),
          const SizedBox(width: 6),
          IconButton(
            tooltip: '添加订阅',
            icon: const Icon(Icons.add_rounded, size: 20),
            onPressed: () => showAddFeedDialog(context, ref),
          ),
          PopupMenuButton<String>(
            tooltip: '导入 / 导出',
            icon: Icon(Icons.more_vert_rounded, size: 20, color: p.muted),
            color: p.surface,
            onSelected: (v) {
              final messenger = ScaffoldMessenger.maybeOf(context);
              switch (v) {
                case 'folder':
                  _newFolder(context);
                case 'import':
                  importOpml(ref, messenger: messenger);
                case 'export':
                  exportOpml(ref, messenger: messenger);
                case 'lan':
                  openLanSync(context);
              }
            },
            itemBuilder: (ctx) => const [
              PopupMenuItem(
                value: 'folder',
                height: 44,
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.create_new_folder_outlined, size: 18),
                  title: Text('新建文件夹', style: TextStyle(fontSize: 13)),
                ),
              ),
              PopupMenuDivider(),
              PopupMenuItem(
                value: 'import',
                height: 44,
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.file_download_outlined, size: 18),
                  title: Text('从 OPML 导入', style: TextStyle(fontSize: 13)),
                ),
              ),
              PopupMenuItem(
                value: 'export',
                height: 44,
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.file_upload_outlined, size: 18),
                  title: Text('导出 OPML 文件', style: TextStyle(fontSize: 13)),
                ),
              ),
              PopupMenuItem(
                value: 'lan',
                height: 44,
                child: ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.qr_code_2_rounded, size: 18),
                  title: Text('局域网同步（扫码）', style: TextStyle(fontSize: 13)),
                ),
              ),
            ],
          ),
          const SizedBox(width: 6),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 30),
        children: [
          if (feeds.isEmpty && names.isEmpty)
            _emptyState(context, p)
          else ...[
            if (unclassified.isNotEmpty)
              ..._folderNode(context, p, _unfiled, unclassified, special: true),
            for (final name in names)
              ..._folderNode(context, p, name, grouped[name] ?? const []),
          ],
          _newFolderRow(context, p),
          const SizedBox(height: 24),
        ],
      ),
    );
  }

  Widget _emptyState(BuildContext context, AppPalette p) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 48, 16, 24),
      child: Column(
        children: [
          Text('还没有订阅', style: TextStyle(fontSize: 13, color: p.muted)),
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            alignment: WrapAlignment.center,
            children: [
              FilledButton(
                onPressed: () => showAddFeedDialog(context, ref),
                child: const Text('添加订阅'),
              ),
              TextButton(
                onPressed: () =>
                    importOpml(ref, messenger: ScaffoldMessenger.maybeOf(context)),
                child: const Text('从 OPML 导入'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 列表底部的「新建文件夹」：侧栏能建，这里也得能建
  Widget _newFolderRow(BuildContext context, AppPalette p) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          hoverColor: p.surfaceAlt.withValues(alpha: 0.5),
          onTap: () => _newFolder(context),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(27, 10, 4, 10),
            child: Row(
              children: [
                Icon(Icons.create_new_folder_outlined, size: 16, color: p.muted),
                const SizedBox(width: 8),
                Text('新建文件夹', style: TextStyle(fontSize: 13, color: p.muted)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _newFolder(BuildContext context) async {
    final name = await promptFolderName(context);
    if (name == null) return;
    createFolder(ref, name);
    if (context.mounted) showNotice(context, '文件夹「$name」已创建');
  }

  static const _unfiled = '__unfiled__';

  /// 一个文件夹节点：标题行 + 展开后的子项（缩进 + 竖线，像文件树）
  List<Widget> _folderNode(
    BuildContext context,
    AppPalette p,
    String key,
    List<Feed> feeds, {
    bool special = false,
  }) {
    final collapsed = _collapsed.contains(key);
    final unread = feeds.fold<int>(0, (n, f) => n + f.unread);
    final name = special ? '未分类' : key;

    final header = _folderRow(context, p, key, name, feeds, unread, collapsed, special);
    final reorderable = special
        ? header
        : FolderDropTarget(
            folder: key,
            onDrop: (dragged, after) =>
                moveFolder(ref, dragged, key, after: after),
            child: DraggableFolder(folder: key, child: header),
          );

    return [
      reorderable,
      AnimatedSize(
        duration: Motion.row,
        curve: Motion.ease,
        alignment: Alignment.topCenter,
        child: collapsed
            ? const SizedBox.shrink()
            : Container(
                margin: const EdgeInsets.only(left: 21),
                decoration: BoxDecoration(
                  border: Border(left: BorderSide(color: p.border.withValues(alpha: 0.7))),
                ),
                child: Column(
                  children: [
                    for (final f in feeds) _row(context, p, f),
                    if (feeds.isEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(31, 6, 4, 8),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Text('空文件夹', style: TextStyle(fontSize: 11.5, color: p.muted)),
                        ),
                      ),
                  ],
                ),
              ),
      ),
    ];
  }

  Widget _folderRow(
    BuildContext context,
    AppPalette p,
    String key,
    String name,
    List<Feed> feeds,
    int unread,
    bool collapsed,
    bool special,
  ) {
    final count = feeds.length;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onSecondaryTapDown: special
            ? null
            : (d) => _showFolderMenuAt(context, key, feeds, d.globalPosition),
        child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          hoverColor: p.surfaceAlt.withValues(alpha: 0.5),
          onTap: () => setState(() {
            if (collapsed) {
              _collapsed.remove(key);
            } else {
              _collapsed.add(key);
            }
          }),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
            child: Row(
              children: [
                AnimatedRotation(
                  turns: collapsed ? -0.25 : 0,
                  duration: Motion.row,
                  curve: Motion.ease,
                  child: Icon(
                    Icons.expand_more_rounded,
                    size: 17,
                    color: p.muted,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(
                  special
                      ? Icons.inbox_outlined
                      : (collapsed ? Icons.folder_rounded : Icons.folder_open_rounded),
                  size: 16,
                  color: p.muted,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: p.text,
                    ),
                  ),
                ),
                if (unread > 0) ...[
                  Text(
                    '$unread',
                    style: TextStyle(fontSize: 11, color: p.accent, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(width: 8),
                ],
                Text('$count 个', style: TextStyle(fontSize: 11, color: p.muted)),
                if (!special)
                  PopupMenuButton<String>(
                    tooltip: '文件夹',
                    icon: Icon(Icons.more_horiz_rounded, size: 18, color: p.muted),
                    color: p.surface,
                    onSelected: (v) {
                      switch (v) {
                        case 'add':
                          showAddFeedDialog(context, ref, folder: key);
                        case 'refresh':
                          ref
                              .read(syncProvider.notifier)
                              .refreshFeeds(feeds);
                        case 'read':
                          ref.read(dbProvider).markAllRead(folder: key);
                          ref.read(feedsProvider.notifier).reload();
                          ref.invalidate(articlesProvider);
                        case 'rename':
                          _renameFolder(key);
                        case 'delete':
                          _deleteFolder(key);
                      }
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: 'add',
                        height: 42,
                        child: Text('添加订阅', style: TextStyle(fontSize: 13)),
                      ),
                      PopupMenuItem(
                        value: 'refresh',
                        height: 42,
                        child: Text('立即更新', style: TextStyle(fontSize: 13)),
                      ),
                      PopupMenuItem(
                        value: 'read',
                        height: 42,
                        child: Text('全部标为已读', style: TextStyle(fontSize: 13)),
                      ),
                      PopupMenuItem(
                        value: 'rename',
                        height: 42,
                        child: Text('重命名文件夹', style: TextStyle(fontSize: 13)),
                      ),
                      PopupMenuDivider(),
                      PopupMenuItem(
                        value: 'delete',
                        height: 42,
                        child: Text('删除文件夹（订阅回到未分类）', style: TextStyle(fontSize: 13)),
                      ),
                    ],
                  )
                else
                  const SizedBox(width: 40),
              ],
            ),
          ),
        ),
        ),
      ),
    );
  }

  /// 文件夹行右键：和「更多」菜单同一套动作
  void _showFolderMenuAt(
    BuildContext context,
    String key,
    List<Feed> feeds,
    Offset at,
  ) {
    showMenuOrSheet(context, at, [
      MenuEntry(
        icon: Icons.add_rounded,
        label: '添加订阅',
        hint: '放进「$key」',
        onTap: () => showAddFeedDialog(context, ref, folder: key),
      ),
      MenuEntry(
        icon: Icons.sync_rounded,
        label: '立即更新',
        hint: feeds.isEmpty ? '文件夹是空的' : '${feeds.length} 个订阅',
        onTap: () => ref.read(syncProvider.notifier).refreshFeeds(feeds),
      ),
      MenuEntry(
        icon: Icons.done_all_rounded,
        label: '全部标为已读',
        onTap: () {
          ref.read(dbProvider).markAllRead(folder: key);
          ref.read(feedsProvider.notifier).reload();
          ref.invalidate(articlesProvider);
        },
      ),
      MenuEntry(
        icon: Icons.drive_file_rename_outline,
        label: '重命名文件夹',
        onTap: () => _renameFolder(key),
      ),
      MenuEntry(
        icon: Icons.folder_delete_outlined,
        label: '删除文件夹',
        hint: '订阅回到未分类',
        danger: true,
        onTap: () => _deleteFolder(key),
      ),
    ], sheetTitle: key);
  }

  Future<void> _renameFolder(String from) async {
    final next = await promptFolderName(context, renameFrom: from);
    if (next == null || next == from) return;
    renameFolder(ref, from, next);
  }

  Future<void> _deleteFolder(String name) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除文件夹', style: TextStyle(fontSize: 15)),
        content: Text('「$name」里的订阅会回到未分类，不会退订。',
            style: const TextStyle(fontSize: 13, height: 1.6)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('删除')),
        ],
      ),
    );
    if (ok != true) return;
    ref.read(dbProvider).deleteFolder(name);
    ref.read(feedsProvider.notifier).reload();
  }

  static String _intervalLabel(int? minutes) => switch (minutes) {
    null => '',
    0 => ' · 只手动',
    60 => ' · 每 1 小时',
    final m when m % 60 == 0 => ' · 每 ${m ~/ 60} 小时',
    final m => ' · 每 $m 分钟',
  };

  Widget _row(BuildContext context, AppPalette p, Feed f) {
    final busy = _busy.contains(f.id) || ref.watch(syncProvider).showProgress;
    // 同一组里可以拖着重排：拖到哪一行就插到它前面
    return FeedDropTarget(
      feedId: f.id,
      onDrop: (draggedId) =>
          ref.read(feedsProvider.notifier).moveBefore(draggedId, f.id),
      child: DraggableFeed(feed: f, child: _rowBody(context, p, f, busy)),
    );
  }

  Widget _rowBody(BuildContext context, AppPalette p, Feed f, bool busy) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 2, 12, 2),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          hoverColor: p.surfaceAlt.withValues(alpha: 0.6),
          onTap: () => showEditFeedDialog(context, ref, f),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 10, 4, 10),
            child: Row(
              children: [
                FeedAvatar(url: f.iconUrl, title: f.title, siteUrl: f.siteUrl, size: 20),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        f.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13.5, color: p.text),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        f.lastError != null
                            ? '更新失败：${f.lastError}'
                            : '${f.unread} 未读 · ${f.lastFetchedAt == null ? '从未更新' : relativeTime(DateTime.fromMillisecondsSinceEpoch(f.lastFetchedAt!))}'
                                '${_intervalLabel(f.refreshInterval)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: f.lastError != null ? p.accent : p.muted,
                        ),
                      ),
                    ],
                  ),
                ),
                if (busy)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 12),
                    child: SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 1.6),
                    ),
                  )
                else
                  IconButton(
                    tooltip: '立即更新',
                    icon: const Icon(Icons.sync_rounded, size: 16),
                    onPressed: () => _refresh(f),
                  ),
                PopupMenuButton<String>(
                  tooltip: '更多',
                  icon: Icon(Icons.more_horiz_rounded, size: 18, color: p.muted),
                  color: p.surface,
                  onSelected: (v) {
                    switch (v) {
                      case 'edit':
                        showEditFeedDialog(context, ref, f);
                      case 'folder':
                        _moveDialog(f);
                      case 'read':
                        ref.read(dbProvider).markAllRead(feedId: f.id);
                        ref.read(feedsProvider.notifier).reload();
                        ref.invalidate(articlesProvider);
                      case 'delete':
                        ref.read(dbProvider).deleteFeed(f.id);
                        ref.read(feedsProvider.notifier).reload();
                        ref.invalidate(articlesProvider);
                    }
                  },
                  itemBuilder: (ctx) => const [
                    PopupMenuItem(value: 'edit', height: 42, child: Text('编辑订阅', style: TextStyle(fontSize: 13))),
                    PopupMenuItem(value: 'folder', height: 42, child: Text('移动到文件夹', style: TextStyle(fontSize: 13))),
                    PopupMenuItem(value: 'read', height: 42, child: Text('全部标为已读', style: TextStyle(fontSize: 13))),
                    PopupMenuDivider(),
                    PopupMenuItem(value: 'delete', height: 42, child: Text('取消订阅', style: TextStyle(fontSize: 13))),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _moveDialog(Feed f) async {
    final folders = ref.read(dbProvider).folderNames();
    final p = AppColors.of(context);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: p.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.7,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 标题钉在顶部，文件夹多了也不跟着滚走
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                child: Text('把《${f.title}》放到',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  children: [
                    ListTile(
                      leading: const Icon(Icons.inbox_outlined, size: 20),
                      title: const Text('未分类'),
                      trailing: (f.folder == null || f.folder!.isEmpty)
                          ? const Icon(Icons.check, size: 16)
                          : null,
                      onTap: () {
                        ref.read(dbProvider).setFeedFolder(f.id, null);
                        ref.read(feedsProvider.notifier).reload();
                        Navigator.pop(ctx);
                      },
                    ),
                    for (final name in folders)
                      ListTile(
                        leading: const Icon(Icons.folder_outlined, size: 20),
                        title: Text(name),
                        trailing: f.folder == name ? const Icon(Icons.check, size: 16) : null,
                        onTap: () {
                          ref.read(dbProvider).setFeedFolder(f.id, name);
                          ref.read(feedsProvider.notifier).reload();
                          Navigator.pop(ctx);
                        },
                      ),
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
