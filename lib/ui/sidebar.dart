import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui/forui.dart';

import '../data/models.dart';
import '../state/providers.dart';
import '../theme.dart';
import 'motion.dart';
import 'add_feed_dialog.dart';
import 'digest_page.dart';
import 'notice.dart';
import 'app_menu.dart';
import 'feed_drag.dart';
import 'edit_feed_dialog.dart';
import 'folder_actions.dart';
import 'folder_drag.dart';
import 'format.dart';
import 'settings_page.dart';
import 'subscriptions_page.dart';

class Sidebar extends ConsumerStatefulWidget {
  const Sidebar({super.key, this.onNavigate});

  /// 窄屏抽屉里选完就关
  final VoidCallback? onNavigate;

  @override
  ConsumerState<Sidebar> createState() => _SidebarState();
}

class _SidebarState extends ConsumerState<Sidebar>
    with SingleTickerProviderStateMixin {
  /// 折叠的文件夹名。存进 settings，重启保持
  late final Set<String> _collapsed = _loadCollapsed();

  /// 侧栏列表内容的坐标基准，滑动高亮在它里面定位
  final GlobalKey _listStackKey = GlobalKey();

  /// 每个可选中行的锚点，用它的矩形算高亮位置
  final Map<String, GlobalKey> _rowKeys = <String, GlobalKey>{};

  /// 本次 build 里还在树上的行 id，用来清理被删掉的行的锚点
  final Set<String> _liveIds = <String>{};

  /// 高亮位置/可见性变化时通知重绘（不重建整个侧栏）
  final ValueNotifier<int> _highlightTick = ValueNotifier<int>(0);

  /// 高亮层是否已就位；首帧布局前为 false，让 NavRow 先自己铺选中底色
  final ValueNotifier<bool> _highlightShown = ValueNotifier<bool>(false);

  late final AnimationController _highlightCtrl;
  Rect? _highlightFrom;
  Rect? _highlightTo;
  String? _highlightId;
  bool _highlightVisible = false;

  @override
  void initState() {
    super.initState();
    _highlightCtrl = AnimationController(
      vsync: this,
      duration: Motion.slideDuration,
    );
  }

  @override
  void dispose() {
    _highlightCtrl.dispose();
    _highlightTick.dispose();
    _highlightShown.dispose();
    super.dispose();
  }

  GlobalKey _anchorKey(String id) {
    _liveIds.add(id);
    return _rowKeys.putIfAbsent(id, GlobalKey.new);
  }

  Widget _anchored(String id, Widget child) =>
      KeyedSubtree(key: _anchorKey(id), child: child);

  /// 当前选中项对应的行 id；AI 日报等不产生选中态的不在其中
  static String? _selectionRowId(Selection sel) {
    if (sel.folder != null && sel.folder!.isNotEmpty) {
      return 'folder:${sel.folder}';
    }
    if (sel.feedId != null) return 'feed:${sel.feedId}';
    if (sel.isAll) {
      return switch (sel.filter) {
        FeedFilter.unread => 'nav:unread',
        FeedFilter.all => 'nav:all',
        FeedFilter.starred => 'nav:starred',
      };
    }
    return null;
  }

  /// 布局完成后对齐高亮：选中项变了就弹簧滑过去，同一项只是挪了位置就直接贴住。
  void _syncHighlight(String? id) {
    if (!mounted) return;
    final stackBox =
        _listStackKey.currentContext?.findRenderObject() as RenderBox?;
    if (stackBox == null || !stackBox.attached) return;

    Rect? rectFor(String rowId) {
      final ctx = _rowKeys[rowId]?.currentContext;
      final box = ctx?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached) return null;
      final topLeft = box.localToGlobal(Offset.zero, ancestor: stackBox);
      final raw = topLeft & box.size;
      // NavRow 根节点上下各有 1px 间距，高亮对齐原来选中底色的矩形
      return Rect.fromLTRB(raw.left, raw.top + 1, raw.right, raw.bottom - 1);
    }

    // 每次同步都清掉已不在树上的行锚点（删除订阅/文件夹、折叠隐藏的子项）
    _rowKeys.removeWhere((key, _) => !_liveIds.contains(key));

    final next = id == null ? null : rectFor(id);
    if (next == null) {
      // 选中的行不在树里（比如所在文件夹折叠了）：先藏起来
      _highlightId = id;
      _highlightFrom = null;
      _highlightTo = null;
      if (_highlightVisible) {
        _highlightVisible = false;
        _highlightShown.value = false;
        _highlightTick.value++;
      }
      return;
    }

    final selectionChanged = id != _highlightId;
    if (selectionChanged &&
        _highlightVisible &&
        _highlightFrom != null &&
        _highlightTo != null) {
      // 从当前画到的位置接着滑，连点两项也不会跳回旧位置
      final current = Rect.lerp(
        _highlightFrom,
        _highlightTo,
        Motion.slideSpring.transform(_highlightCtrl.value),
      )!;
      _highlightFrom = current;
      _highlightTo = next;
      _highlightId = id;
      _highlightCtrl.forward(from: 0);
    } else if (selectionChanged || !_highlightVisible) {
      // 首次进入（或从隐藏恢复）不做动画，直接落位
      _highlightFrom = next;
      _highlightTo = next;
      _highlightId = id;
      _highlightVisible = true;
      _highlightShown.value = true;
      _highlightCtrl.value = 1;
    } else if (_highlightTo != next) {
      // 同一项但布局变了（折叠展开、拖拽重排、窗口缩放）：直接贴到新位置
      _highlightFrom = next;
      _highlightTo = next;
      _highlightCtrl.value = 1;
    } else {
      return;
    }
    _highlightTick.value++;
  }

  Widget _buildHighlight(BuildContext context) {
    final from = _highlightFrom;
    final to = _highlightTo;
    if (!_highlightVisible || from == null || to == null) {
      return const Positioned(
        left: 0,
        top: 0,
        width: 0,
        height: 0,
        child: SizedBox.shrink(),
      );
    }
    final t = Motion.slideSpring.transform(_highlightCtrl.value);
    final rect = Rect.lerp(from, to, t)!;
    final p = AppColors.of(context);
    return Positioned(
      left: rect.left,
      top: rect.top,
      width: rect.width,
      height: rect.height,
      child: IgnorePointer(
        key: const ValueKey('nav:highlight'),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: p.surfaceAlt,
            borderRadius: BorderRadius.circular(8),
          ),
        ),
      ),
    );
  }

  Set<String> _loadCollapsed() {
    final raw = ref.read(dbProvider).setting('collapsedFolders') ?? '';
    return raw.split(',').where((s) => s.trim().isNotEmpty).toSet();
  }

  void _toggleFolder(String name) {
    setState(() {
      if (!_collapsed.remove(name)) _collapsed.add(name);
    });
    ref.read(dbProvider).setSetting('collapsedFolders', _collapsed.join(','));
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final feeds = ref.watch(feedsProvider);
    final sel = ref.watch(selectionProvider);
    // 收藏数 / 文件夹名都走 provider 缓存，不在 build 里同步查库
    final starred = ref.watch(starredCountProvider);
    final unread = feeds.fold<int>(0, (n, f) => n + f.unread);

    // 按文件夹分组；folder 为空的是「未分类」
    final grouped = <String, List<Feed>>{};
    for (final f in feeds) {
      final key = (f.folder == null || f.folder!.isEmpty) ? '' : f.folder!;
      grouped.putIfAbsent(key, () => []).add(f);
    }
    // 文件夹以 folders 表为准，这样空文件夹也显示得出来
    final folderNames = ref.watch(folderNamesProvider);
    final showFolderHeaders = folderNames.isNotEmpty;
    final loose = grouped[''] ?? const <Feed>[];

    final selectedRowId = _selectionRowId(sel);
    _liveIds.clear();
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncHighlight(selectedRowId));

    return Container(
      color: p.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 20, 10, 10),
            child: Row(
              children: [
                Text(
                  '墨读',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                    color: p.text,
                  ),
                ),
                const Spacer(),
                _IconAction(
                  icon: FLucideIcons.slidersHorizontal,
                  tooltip: '订阅管理',
                  size: 17,
                  onTap: () => openSubscriptions(context),
                ),
              ],
            ),
          ),
          Expanded(
            child: _SlidingHighlightScope(
              visible: _highlightShown,
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                children: [
                  Stack(
                    key: _listStackKey,
                    clipBehavior: Clip.none,
                    children: [
                      // 单一滑动高亮层，垫在所有行下面，不拦手势
                      AnimatedBuilder(
                        animation: Listenable.merge([
                          _highlightCtrl,
                          _highlightTick,
                        ]),
                        builder: (context, _) => _buildHighlight(context),
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const SizedBox(height: 4),
                          _anchored(
                            'nav:unread',
                            NavRow(
                              icon: FLucideIcons.inbox,
                              label: '未读',
                              count: unread,
                              selected:
                                  sel.isAll && sel.filter == FeedFilter.unread,
                              onTap: () {
                                ref.read(selectionProvider.notifier)
                                  ..selectFeed(null)
                                  ..setFilter(FeedFilter.unread);
                                widget.onNavigate?.call();
                              },
                            ),
                          ),
                          _anchored(
                            'nav:all',
                            NavRow(
                              icon: FLucideIcons.newspaper,
                              label: '全部文章',
                              selected: sel.isAll && sel.filter == FeedFilter.all,
                              onTap: () {
                                ref.read(selectionProvider.notifier)
                                  ..selectFeed(null)
                                  ..setFilter(FeedFilter.all);
                                widget.onNavigate?.call();
                              },
                            ),
                          ),
                          _anchored(
                            'nav:starred',
                            NavRow(
                              icon: FLucideIcons.star,
                              label: '收藏',
                              count: starred,
                              selected:
                                  sel.isAll && sel.filter == FeedFilter.starred,
                              onTap: () {
                                ref.read(selectionProvider.notifier)
                                  ..selectFeed(null)
                                  ..setFilter(FeedFilter.starred);
                                widget.onNavigate?.call();
                              },
                            ),
                          ),
                          NavRow(
                            key: const ValueKey('nav:ai-digest'),
                            icon: FLucideIcons.sparkles,
                            label: 'AI 日报',
                            selected: false,
                            onTap: () {
                              widget.onNavigate?.call();
                              openDigest(context);
                            },
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(10, 18, 4, 6),
                            child: Row(
                              children: [
                                Text(
                                  '订阅',
                                  style: TextStyle(
                                    fontSize: 11,
                                    letterSpacing: 0.8,
                                    fontWeight: FontWeight.w600,
                                    color: p.muted,
                                  ),
                                ),
                                const Spacer(),
                                _IconAction(
                                  icon: FLucideIcons.folderPlus,
                                  tooltip: '新建文件夹',
                                  size: 15,
                                  onTap: () => _newFolderDialog(context, ref),
                                ),
                              ],
                            ),
                          ),
                          ..._buildTree(
                            context: context,
                            p: p,
                            sel: sel,
                            folderNames: folderNames,
                            grouped: grouped,
                            loose: loose,
                            showFolderHeaders: showFolderHeaders,
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          FDivider(
            style: FDividerStyle(color: p.border, padding: EdgeInsets.zero),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: FButton(
                    onPress: () => showAddFeedDialog(context, ref),
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.md,
                    mainAxisAlignment: MainAxisAlignment.start,
                    prefix: Icon(FLucideIcons.plus, size: 18, color: p.muted),
                    child: Text(
                      '添加订阅',
                      style: TextStyle(fontSize: 13.5, color: p.muted),
                    ),
                  ),
                ),
                _IconAction(
                  icon: FLucideIcons.settings,
                  tooltip: '设置',
                  onTap: () => openSettings(context),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildTree({
    required BuildContext context,
    required AppPalette p,
    required Selection sel,
    required List<String> folderNames,
    required Map<String, List<Feed>> grouped,
    required List<Feed> loose,
    required bool showFolderHeaders,
  }) {
    final out = <Widget>[];
    final chevron = context.theme.icons.chevronDown;
    final ellipsis = context.theme.icons.ellipsis;

    for (final name in folderNames) {
      final children = grouped[name] ?? const <Feed>[];
      final folderUnread = children.fold<int>(0, (n, f) => n + f.unread);
      final collapsed = _collapsed.contains(name);
      final selected = sel.folder == name;

      out.add(
        _FolderDropTarget(
          folder: name,
          onDrop: (feedId) => _moveFeedTo(ref, feedId, name),
          child: FolderDropTarget(
            folder: name,
            onDrop: (dragged, after) =>
                moveFolder(ref, dragged, name, after: after),
            child: DraggableFolder(
              folder: name,
              child: _anchored(
                'folder:$name',
                NavRow(
                  key: ValueKey('folder:$name'),
                leading: Icon(
                  collapsed ? FLucideIcons.folder : FLucideIcons.folderOpen,
                  size: 16,
                  color: selected ? p.accent : p.muted,
                ),
                label: name,
                count: folderUnread,
                selected: selected,
                // 桌面端用折叠箭头；移动端长按被拖动占了，箭头换成同宽的菜单按钮，
                // 不再额外多占一列空间；折叠/展开直接点文件夹行
                trailing: preferDesktopMenus
                    ? AnimatedRotation(
                        turns: collapsed ? -0.25 : 0,
                        duration: Motion.hover,
                        curve: Motion.ease,
                        child: IconTheme(
                          data: IconThemeData(size: 15, color: p.muted),
                          child: chevron(context),
                        ),
                      )
                    : IconTheme(
                        data: IconThemeData(size: 15, color: p.muted),
                        child: ellipsis(context),
                      ),
                onTap: () {
                  final wasSelected = selected;
                  ref.read(selectionProvider.notifier)
                    ..selectFolder(name)
                    ..setFilter(FeedFilter.all);
                  // 已经选中这个文件夹再点一次 = 折叠/展开；没选中时点它只展开
                  if (collapsed || wasSelected) _toggleFolder(name);
                },
                onTrailingTap: preferDesktopMenus
                    ? () => _toggleFolder(name)
                    : () => _folderMenu(context, ref, name, children),
                onLongPress: () => _folderMenu(context, ref, name, children),
                onSecondaryTapDown: (d) =>
                    _folderMenu(context, ref, name, children, at: d.globalPosition),
                ),
              ),
            ),
          ),
        ),
      );

      out.add(
        AnimatedSize(
          duration: Motion.row,
          curve: Motion.ease,
          alignment: Alignment.topCenter,
          child: collapsed
              ? const SizedBox.shrink()
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final f in children)
                      Padding(
                        padding: const EdgeInsets.only(left: 10),
                        child: _feedRow(context, ref, p, sel, f),
                      ),
                  ],
                ),
        ),
      );
    }

    if (showFolderHeaders) {
      out.add(
        _FolderDropTarget(
          folder: null,
          onDrop: (feedId) => _moveFeedTo(ref, feedId, null),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 14, 10, 4),
            child: Text(
              '未分类',
              style: TextStyle(
                fontSize: 11,
                letterSpacing: 0.6,
                color: p.muted,
              ),
            ),
          ),
        ),
      );
    }

    for (final f in loose) {
      out.add(_feedRow(context, ref, p, sel, f));
    }

    if (folderNames.isEmpty && loose.isEmpty) {
      out.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
          child: Text(
            '还没有订阅。点下面的「添加订阅」粘个地址试试。',
            style: TextStyle(fontSize: 12, height: 1.6, color: p.muted),
          ),
        ),
      );
    }
    return out;
  }

  Widget _feedRow(
    BuildContext context,
    WidgetRef ref,
    AppPalette p,
    Selection sel,
    Feed f,
  ) {
    final row = _anchored(
      'feed:${f.id}',
      NavRow(
        key: ValueKey('feed:${f.id}'),
        leading: FeedAvatar(
          url: f.iconUrl,
          title: f.title,
          siteUrl: f.siteUrl,
          size: 16,
        ),
        label: f.title,
        count: f.unread,
        selected: sel.feedId == f.id,
        warn: f.lastError != null,
        onTap: () {
          ref.read(selectionProvider.notifier)
            ..selectFeed(f.id)
            ..setFilter(FeedFilter.all);
          widget.onNavigate?.call();
        },
        onLongPress: () => _feedMenu(context, ref, f),
        onSecondaryTapDown: (d) =>
            _feedMenu(context, ref, f, at: d.globalPosition),
      ),
    );

    // 拖拽：拖到文件夹上移进去，拖到另一个订阅上插到它前面
    return FeedDropTarget(
      feedId: f.id,
      onDrop: (draggedId) =>
          ref.read(feedsProvider.notifier).moveBefore(draggedId, f.id),
      child: DraggableFeed(feed: f, child: row),
    );
  }

  /// 把一个订阅挪到文件夹（null = 未分类），放到那一组的最后
  void _moveFeedTo(WidgetRef ref, int feedId, String? folder) {
    final target = (folder == null || folder.isEmpty) ? null : folder;
    final feed = ref
        .read(feedsProvider)
        .where((f) => f.id == feedId)
        .firstOrNull;
    if (feed == null || feed.folder == target) return;
    ref.read(feedsProvider.notifier).moveToFolder(feedId, target);
    // 拖进去的文件夹顺手展开，能看到结果
    if (target != null && _collapsed.remove(target)) {
      setState(() {});
      ref.read(dbProvider).setSetting('collapsedFolders', _collapsed.join(','));
    }
  }

  // ------------------------------------------------------------------ 菜单

  void _feedMenu(BuildContext context, WidgetRef ref, Feed f, {Offset? at}) {
    showMenuOrSheet(context, at, [
      MenuEntry(
        icon: FLucideIcons.squarePen,
        label: '编辑订阅',
        onTap: () => showEditFeedDialog(context, ref, f),
      ),
      MenuEntry(
        icon: FLucideIcons.folderInput,
        label: '移动到文件夹',
        onTap: () => _moveToFolder(context, ref, f, at: at),
      ),
      MenuEntry(
        icon: FLucideIcons.checkCheck,
        label: '全部标为已读',
        onTap: () {
          ref.read(dbProvider).markAllRead(feedId: f.id);
          ref.read(articlesProvider.notifier).applyAllRead();
          _refresh(ref);
        },
      ),
      MenuEntry(
        icon: FLucideIcons.refreshCw,
        label: '立即更新',
        onTap: () async {
          List<int> freshIds = const [];
          try {
            freshIds = (await ref.read(feedServiceProvider).refresh(f))
                .addedIds;
          } catch (_) {}
          _refresh(ref);
          if (freshIds.isNotEmpty) {
            unawaited(
              ref.read(listTranslatorProvider.notifier).translate(freshIds),
            );
          }
        },
      ),
      MenuEntry(
        icon: FLucideIcons.trash2,
        label: '取消订阅',
        danger: true,
        onTap: () {
          ref.read(dbProvider).deleteFeed(f.id);
          final sel = ref.read(selectionProvider);
          if (sel.feedId == f.id) {
            ref.read(selectionProvider.notifier).selectFeed(null);
          }
          _refresh(ref);
        },
      ),
    ], sheetTitle: f.title);
  }

  void _folderMenu(
    BuildContext context,
    WidgetRef ref,
    String name,
    List<Feed> children, {
    Offset? at,
  }) {
    showMenuOrSheet(context, at, [
      MenuEntry(
        icon: FLucideIcons.plus,
        label: '添加订阅',
        hint: '放进「$name」',
        onTap: () => showAddFeedDialog(context, ref, folder: name),
      ),
      MenuEntry(
        icon: FLucideIcons.refreshCw,
        label: '立即更新',
        hint: children.isEmpty ? '文件夹是空的' : '${children.length} 个订阅',
        onTap: () =>
            ref.read(syncProvider.notifier).refreshScope(folder: name),
      ),
      MenuEntry(
        icon: FLucideIcons.folderPen,
        label: '重命名文件夹',
        onTap: () => _newFolderDialog(context, ref, renameFrom: name),
      ),
      MenuEntry(
        icon: FLucideIcons.checkCheck,
        label: '全部标为已读',
        onTap: () {
          final db = ref.read(dbProvider);
          for (final f in children) {
            db.markAllRead(feedId: f.id);
          }
          _refresh(ref);
        },
      ),
      MenuEntry(
        icon: FLucideIcons.folderX,
        label: '删除文件夹',
        hint: '订阅移到未分类',
        danger: true,
        onTap: () {
          ref.read(dbProvider).deleteFolder(name);
          final sel = ref.read(selectionProvider);
          if (sel.folder == name) {
            ref.read(selectionProvider.notifier).selectFolder(null);
          }
          _refresh(ref);
        },
      ),
    ], sheetTitle: name);
  }

  void _moveToFolder(
    BuildContext context,
    WidgetRef ref,
    Feed f, {
    Offset? at,
  }) {
    final folders = ref.read(dbProvider).folderNames();
    showMenuOrSheet(context, at, [
      MenuEntry(
        icon: FLucideIcons.inbox,
        label: '未分类',
        hint: (f.folder == null || f.folder!.isEmpty) ? '当前' : null,
        onTap: () {
          ref.read(dbProvider).setFeedFolder(f.id, null);
          _refresh(ref);
        },
      ),
      for (final name in folders)
        MenuEntry(
          icon: FLucideIcons.folder,
          label: name,
          hint: f.folder == name ? '当前' : null,
          onTap: () {
            ref.read(dbProvider).setFeedFolder(f.id, name);
            _refresh(ref);
          },
        ),
      MenuEntry(
        icon: FLucideIcons.folderPlus,
        label: '新建文件夹…',
        onTap: () => _newFolderDialog(context, ref, moveFeed: f),
      ),
    ]);
  }

  Future<void> _newFolderDialog(
    BuildContext context,
    WidgetRef ref, {
    String? renameFrom,
    Feed? moveFeed,
  }) async {
    final value = await _promptFolderName(context, renameFrom: renameFrom);
    if (value == null) return;
    if (renameFrom != null) {
      renameFolder(ref, renameFrom, value);
    } else {
      createFolder(ref, value, moveFeed: moveFeed);
    }
    if (context.mounted && renameFrom == null && moveFeed == null) {
      showNotice(context, '文件夹「$value」已创建，右键订阅可以移进去');
    }
  }

  void _refresh(WidgetRef ref) {
    ref.read(feedsProvider.notifier).reload();
    ref.invalidate(articlesProvider);
  }
}

/// 新建 / 重命名文件夹的 Forui 弹窗。返回去掉首尾空格的名字；取消或空名返回 null。
Future<String?> _promptFolderName(BuildContext context, {String? renameFrom}) {
  return showFDialog<String>(
    context: context,
    useSafeArea: true,
    builder: (context, style, animation) => _FolderNameDialog(
      renameFrom: renameFrom,
      animation: animation,
    ),
  );
}

class _FolderNameDialog extends StatefulWidget {
  const _FolderNameDialog({this.renameFrom, this.animation});

  final String? renameFrom;
  final Animation<double>? animation;

  @override
  State<_FolderNameDialog> createState() => _FolderNameDialogState();
}

class _FolderNameDialogState extends State<_FolderNameDialog> {
  // 弹窗自己持有控制器：pop 之后还有退场动画，外面提前 dispose 会炸
  late final _ctrl = TextEditingController(text: widget.renameFrom ?? '');

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _ctrl.text.trim();
    if (value.isEmpty) return;
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    return FDialog(
      animation: widget.animation,
      constraints: const BoxConstraints(minWidth: 320, maxWidth: 380),
      builder: (context, style) {
        final content = Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.renameFrom == null ? '新建文件夹' : '重命名文件夹',
                style: style.titleTextStyle,
              ),
              const SizedBox(height: 12),
              FTextField(
                control: FTextFieldControl.managed(controller: _ctrl),
                hint: '例如：科技、设计、每日必读',
                autofocus: true,
                onSubmit: (_) => _submit(),
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  FButton(
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.sm,
                    onPress: () => Navigator.of(context).pop(),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 8),
                  FButton(
                    size: FButtonSizeVariant.sm,
                    onPress: _submit,
                    child: const Text('确定'),
                  ),
                ],
              ),
            ],
          ),
        );
        final animation = widget.animation;
        if (animation == null) return content;
        return AnimatedBuilder(
          animation: animation,
          child: content,
          builder: (context, child) => Transform.translate(
            // Magpie 弹窗：从下方 24px 处按阻尼弹簧升到位
            offset: Offset(0, 24 * (1 - Motion.spring.transform(animation.value))),
            child: child,
          ),
        );
      },
    );
  }
}

class NavRow extends StatelessWidget {
  const NavRow({
    super.key,
    required this.label,
    required this.selected,
    this.icon,
    this.leading,
    this.trailing,
    this.count,
    this.onTap,
    this.onLongPress,
    this.onSecondaryTap,
    this.onSecondaryTapDown,
    this.onTrailingTap,
    this.warn = false,
    this.hidden = false,
  });

  final String label;
  final bool selected;
  final IconData? icon;
  final Widget? leading;
  final Widget? trailing;
  final int? count;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onSecondaryTap;
  final void Function(TapDownDetails)? onSecondaryTapDown;
  final VoidCallback? onTrailingTap;
  final bool warn;
  final bool hidden;

  @override
  Widget build(BuildContext context) {
    if (hidden) return const SizedBox.shrink();
    final scope = _SlidingHighlightScope.maybeOf(context);
    if (scope == null) return _buildRow(context, false);
    // 高亮层还没就位（首帧）时先自己铺底色，避免选中行闪空 1 帧
    return ValueListenableBuilder<bool>(
      valueListenable: scope.visible,
      builder: (context, highlightShown, _) =>
          _buildRow(context, highlightShown),
    );
  }

  Widget _buildRow(BuildContext context, bool sliding) {
    final p = AppColors.of(context);
    final radius = BorderRadius.circular(8);

    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      child: Row(
        children: [
          SizedBox(
            width: 22,
            child:
                leading ??
                TweenAnimationBuilder<Color?>(
                  tween: ColorTween(
                    end: selected ? p.accent : p.muted,
                  ),
                  duration: Motion.hover,
                  curve: Motion.colorEase,
                  builder: (_, color, _) => Icon(icon, size: 17, color: color),
                ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: AnimatedDefaultTextStyle(
              duration: Motion.hover,
              curve: Motion.colorEase,
              style: TextStyle(
                fontSize: 13.5,
                color: warn ? p.accent : p.text,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          if (warn)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Icon(
                FLucideIcons.circleAlert,
                size: 13,
                color: p.accent,
              ),
            ),
          if ((count ?? 0) > 0)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Text(
                '$count',
                style: TextStyle(
                  fontSize: 11.5,
                  color: selected ? p.accent : p.muted,
                ),
              ),
            ),
          if (trailing != null)
            FTappable(
              behavior: HitTestBehavior.opaque,
              onPress: onTrailingTap,
              style: const FTappableStyleDelta.delta(
                motion: FTappableMotion.none,
              ),
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: trailing,
              ),
            ),
        ],
      ),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: FTappable(
        selected: selected,
        behavior: HitTestBehavior.opaque,
        onPress: onTap,
        onLongPress: onLongPress,
        onSecondaryPress: onSecondaryTap,
        onSecondaryPressDown: onSecondaryTapDown,
        style: const FTappableStyleDelta.delta(
          motion: FTappableMotion.none,
        ),
        builder: (context, variants, child) {
          final pressed = variants.contains(FTappableVariant.pressed);
          final hovered = variants.contains(FTappableVariant.hovered);
          final base = selected && !sliding
              ? p.surfaceAlt
              : const Color(0x00000000);
          final overlay = pressed
              ? p.accent.withValues(alpha: 0.07)
              : hovered
                  ? p.accent.withValues(alpha: 0.045)
                  : const Color(0x00000000);
          final color = Color.alphaBlend(overlay, base);
          return AnimatedContainer(
            duration: sliding ? Motion.hover : Motion.row,
            curve: sliding ? Motion.colorEase : Motion.ease,
            decoration: BoxDecoration(
              color: color,
              borderRadius: radius,
            ),
            child: child,
          );
        },
        child: content,
      ),
    );
  }
}

/// 告诉 [NavRow]：高亮层就位后选中底色由外面的滑动高亮层统一绘制，自己只画叠加。
class _SlidingHighlightScope extends InheritedWidget {
  const _SlidingHighlightScope({
    required this.visible,
    required super.child,
  });

  /// 高亮层是否已经定位完成；首帧为 false
  final ValueListenable<bool> visible;

  static _SlidingHighlightScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SlidingHighlightScope>();

  @override
  bool updateShouldNotify(_SlidingHighlightScope oldWidget) =>
      oldWidget.visible != visible;
}

class _IconAction extends StatelessWidget {
  const _IconAction({
    required this.icon,
    required this.tooltip,
    this.onTap,
    this.size = 18,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return FTooltip(
      tipBuilder: (context, controller) => Text(tooltip),
      child: FButton.icon(
        onPress: onTap,
        variant: FButtonVariant.ghost,
        size: FButtonSizeVariant.md,
        builder: (context, style, iconStyle, child) => IconTheme(
          data: iconStyle.copyWith(color: p.muted),
          child: child ?? const SizedBox.shrink(),
        ),
        child: Icon(icon, size: size),
      ),
    );
  }
}

/// 文件夹行同时是拖放目标：把订阅拖上来就放进去
class _FolderDropTarget extends StatelessWidget {
  const _FolderDropTarget({
    required this.folder,
    required this.onDrop,
    required this.child,
  });

  /// null 表示「未分类」
  final String? folder;
  final void Function(int feedId) onDrop;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return DragTarget<int>(
      onWillAcceptWithDetails: (_) => true,
      onAcceptWithDetails: (details) => onDrop(details.data),
      builder: (context, candidate, rejected) {
        final hovering = candidate.isNotEmpty;
        return AnimatedContainer(
          duration: Motion.hover,
          curve: Motion.colorEase,
          decoration: BoxDecoration(
            color: hovering
                ? p.accent.withValues(alpha: 0.10)
                : const Color(0x00000000),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: hovering
                  ? p.accent.withValues(alpha: 0.5)
                  : const Color(0x00000000),
            ),
          ),
          child: child,
        );
      },
    );
  }
}
