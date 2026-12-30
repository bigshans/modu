import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui/forui.dart';

import '../data/models.dart';
import '../services/translation.dart';
import '../state/providers.dart';
import '../theme.dart';
import 'forui_theme.dart';
import 'motion.dart';
import 'add_feed_dialog.dart';
import 'notice.dart';
import 'app_menu.dart';
import 'web_page.dart';
import 'article_actions.dart';
import 'date_filter_dialog.dart';
import 'date_grouping.dart';
import 'format.dart';

class ArticleList extends ConsumerStatefulWidget {
  const ArticleList({
    super.key,
    required this.selectedId,
    required this.onOpen,
    this.onMenu,
    this.compact = false,
    this.onFocusRequested,
  });

  final int? selectedId;
  final ValueChanged<Article> onOpen;
  final VoidCallback? onMenu;
  final bool compact;

  /// 鼠标点进列表时把键盘焦点从阅读区收回来（这样 j/k 又能翻文章）
  final VoidCallback? onFocusRequested;

  @override
  ConsumerState<ArticleList> createState() => _ArticleListState();
}

class _ArticleListState extends ConsumerState<ArticleList> {
  bool _searching = false;
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  final _scrollCtrl = ScrollController();

  /// 行 id → 该行当前挂在树上的 RenderBox（选中高亮层据此定位、跟着滚动走）
  final _rowBoxes = _RowBoxRegistry();

  /// 屏幕上露出来的、还没译文的文章；攒一下再一起翻，滚动时不会一篇一条请求
  final _pendingTranslation = <int>{};
  final _requestedTranslation = <int>{};
  Timer? _translationTimer;

  /// 上一次已经提示过的翻译错误，别一批一批地弹
  String? _shownTranslationError;

  /// 当前可见行的位置（id → 顶边 global y），按从上到下推进已读用
  final _visibleTops = <int, double>{};
  Timer? _readTicker;

  /// build 时存一份 ArticlesNotifier：行销毁回调里不能再去查 ref
  /// （此时元素树正在拆，查祖先会报 deactivated widget）
  ArticlesNotifier? _articlesNotifier;

  /// 搜索输入防抖：别每敲一个字就全量查一次库
  Timer? _searchDebounce;

  /// 某一行可见性/位置变化：null 表示离开视口
  void _onTileLayout(int id, double? top) {
    if (top == null) {
      _visibleTops.remove(id);
      // 离开视野再回来就算重新看过，解除「手动未读」的保护
      _articlesNotifier?.releaseKeepUnread(id);
      return;
    }
    _visibleTops[id] = top;
    _ensureReadTicker();
  }

  /// 有可见的未读行就开始「滴答」，每拍只标当前最靠上的那条
  void _ensureReadTicker() {
    if (_readTicker?.isActive ?? false) return;
    if (!ref.read(autoReadOnViewProvider)) return;
    if (_topmostVisibleUnread() == null) return;
    _readTicker = Timer.periodic(
      const Duration(milliseconds: 180),
      (_) => _tickRead(),
    );
  }

  void _stopReadTicker() {
    _readTicker?.cancel();
    _readTicker = null;
  }

  Article? _topmostVisibleUnread() {
    final items =
        ref.read(articlesProvider).asData?.value.items ?? const <Article>[];
    Article? pick;
    var best = double.infinity;
    final notifier = ref.read(articlesProvider.notifier);
    for (final a in items) {
      if (a.read) continue;
      // 用户刚手动标了未读，别在它还看得见时又给标回已读
      if (notifier.isKeptUnread(a.id)) continue;
      final top = _visibleTops[a.id];
      if (top == null) continue;
      if (top < best) {
        best = top;
        pick = a;
      }
    }
    return pick;
  }

  /// 一次只标一条，按从上到下的顺序慢慢推进，未读数也是一条条减
  void _tickRead() {
    if (!ref.read(autoReadOnViewProvider)) {
      _stopReadTicker();
      return;
    }
    final next = _topmostVisibleUnread();
    if (next == null) {
      _stopReadTicker();
      return;
    }
    ref.read(dbProvider).markReadMany([next.id]);
    // 计数由 ArticlesNotifier 的防抖同步统一刷新，不要每 180ms 拉一次 feeds
    ref.read(articlesProvider.notifier).applyReadMany([next.id]);
  }

  /// 鼠标悬停停留：当作「正在看这条」，立刻标
  void _onTileSeen(int id) {
    if (!ref.read(autoReadOnViewProvider)) return;
    final notifier = ref.read(articlesProvider.notifier);
    if (notifier.isKeptUnread(id)) return;
    final current = ref
        .read(articlesProvider)
        .asData
        ?.value
        .items
        .where((a) => a.id == id)
        .firstOrNull;
    if (current == null || current.read) return;
    ref.read(dbProvider).markReadMany([id]);
    ref.read(articlesProvider.notifier).applyReadMany([id]);
  }

  /// 某个列表项真正显示在屏幕上了（只在可见时才调）。攒 400ms 一起发。
  void _onTileVisible(int id) {
    if (_requestedTranslation.contains(id)) return;
    _pendingTranslation.add(id);
    _translationTimer?.cancel();
    _translationTimer = Timer(
      const Duration(milliseconds: 400),
      _flushTranslations,
    );
  }

  void _flushTranslations() {
    // 快滑的时候可能攒出一大把，一批最多发这么多，剩下的下一拍再来
    final ids = _pendingTranslation.take(20).toList(growable: false);
    _pendingTranslation.removeAll(ids);
    if (ids.isEmpty) return;
    _requestedTranslation.addAll(ids);
    unawaited(ref.read(listTranslatorProvider.notifier).translate(ids));
    if (_pendingTranslation.isNotEmpty) {
      _translationTimer = Timer(
        const Duration(milliseconds: 400),
        _flushTranslations,
      );
    }
  }

  void _closeSearch() {
    _searchDebounce?.cancel();
    _searchCtrl.clear();
    ref.read(searchProvider.notifier).set('');
    if (mounted) setState(() => _searching = false);
  }

  void _onSearchChanged(String v) {
    _searchDebounce?.cancel();
    final q = v.trim();
    // 输入停下来 250ms 再查，连续打字时不至于每个字查一次库、列表闪一次
    _searchDebounce = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      ref.read(searchProvider.notifier).set(q);
    });
  }

  void _focusSearch() {
    if (!mounted) return;
    setState(() => _searching = true);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _searchFocus.requestFocus(),
    );
  }

  /// 离底部还有 800px 就开始取下一页，滚动时不会看到空白
  void _maybeLoadMore() {
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    if (pos.pixels >= pos.maxScrollExtent - 800) {
      ref.read(articlesProvider.notifier).loadMore();
    }
  }

  /// 下拉刷新：更新当前选中的范围（订阅/文件夹/全部）
  Future<void> _pullRefresh() {
    final sel = ref.read(selectionProvider);
    return ref
        .read(syncProvider.notifier)
        .refreshScope(feedId: sel.feedId, folder: sel.folder);
  }

  void _markAllRead() {
    final sel = ref.read(selectionProvider);
    ref.read(dbProvider).markAllRead(feedId: sel.feedId);
    ref.read(feedsProvider.notifier).reload();
    ref.read(articlesProvider.notifier).applyAllRead();
  }

  /// 双击顶栏回到顶部
  void _scrollToTop() {
    if (!_scrollCtrl.hasClients) return;
    if (_scrollCtrl.position.pixels <= 0) return;
    _scrollCtrl.animateTo(
      0,
      duration: Motion.normal,
      curve: Motion.ease,
    );
  }

  /// 换列表（切订阅 / 文件夹 / 筛选、改搜索词）时回到顶部。
  /// 不重置的话新列表会沿用旧滚动位置，一进来就停在半截地方。
  void _resetScroll() {
    if (!mounted || !_scrollCtrl.hasClients) return;
    if (_scrollCtrl.position.pixels > 0) _scrollCtrl.jumpTo(0);
  }

  @override
  void dispose() {
    _stopReadTicker();
    _translationTimer?.cancel();
    _searchDebounce?.cancel();
    _scrollCtrl.removeListener(_maybeLoadMore);
    _rowBoxes.dispose();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    _articlesNotifier = ref.read(articlesProvider.notifier);
    // `/` 快捷键：外部把计数加一，这里就打开搜索框
    ref.listen<int>(searchFocusRequestProvider, (prev, next) {
      if (prev != next) _focusSearch();
    });
    // 列表翻译：出错别闷着，界面上能看到为什么没有译文
    ref.listen<ListTranslationState>(listTranslatorProvider, (prev, next) {
      final err = next.error;
      if (err == null || err == prev?.error || err == _shownTranslationError) {
        return;
      }
      _shownTranslationError = err;
      showNotice(context, '列表翻译失败：$err', error: true);
    });
    // 翻译设置改了（比如刚打开自动翻译）：屏幕上看得见的重新过一遍
    ref.listen<TranslationSettings>(settingsProvider, (prev, next) {
      if (prev?.autoTranslate == next.autoTranslate &&
          prev?.targetLang == next.targetLang &&
          prev?.bilingual == next.bilingual &&
          prev?.engine == next.engine) {
        return;
      }
      _requestedTranslation.clear();
      if (mounted) setState(() {});
    });
    // 一轮更新结束：之前翻失败/没排上的可见文章要重新给一次机会，
    // 否则用户反复下拉刷新也永远等不到它们被翻
    ref.listen<SyncState>(syncProvider, (prev, next) {
      if (prev == null || !prev.refreshing || next.refreshing) return;
      _requestedTranslation.clear();
      if (mounted) setState(() {});
    });
    final sel = ref.watch(selectionProvider);
    // 换了订阅 / 文件夹 / 筛选：列表是新内容了，滚回顶部
    ref.listen<Selection>(selectionProvider, (prev, next) {
      if (prev?.feedId == next.feedId &&
          prev?.folder == next.folder &&
          prev?.filter == next.filter) {
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) => _resetScroll());
    });
    // 搜索词变了也是换了一份列表
    ref.listen<String>(searchProvider, (prev, next) {
      if (prev == next) return;
      WidgetsBinding.instance.addPostFrameCallback((_) => _resetScroll());
    });
    // 日期筛选变了同理：新的日期范围就是一份新列表
    ref.listen<DateFilter>(dateFilterProvider, (prev, next) {
      if (prev == next) return;
      WidgetsBinding.instance.addPostFrameCallback((_) => _resetScroll());
    });
    final feeds = ref.watch(feedsProvider);
    final articles = ref.watch(articlesProvider);
    final dateFilter = ref.watch(dateFilterProvider);

    final feedTitle = sel.folder != null && sel.folder!.isNotEmpty
        ? sel.folder!
        : sel.feedId == null
        ? switch (sel.filter) {
            FeedFilter.unread => '未读',
            FeedFilter.starred => '收藏',
            FeedFilter.all => '全部文章',
          }
        : (feeds.where((f) => f.id == sel.feedId).firstOrNull?.title ?? '');

    final q = ref.watch(searchProvider);

    final content = Listener(
      onPointerDown: (_) => widget.onFocusRequested?.call(),
      child: Container(
        color: p.bg,
        child: Column(
          children: [
            SizedBox(
              // 与阅读页顶栏同高（56 + 1px 分隔线）
              height: 56,
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  widget.onMenu != null ? 4 : 18,
                  0,
                  6,
                  0,
                ),
                child: LayoutBuilder(
                  builder: (context, bar) {
                    // 手机顶栏塞不下四个按钮：只留搜索，更新/全部已读收进「更多」，
                    // 标题才不至于被挤成一个省略号
                    final tight = widget.onMenu != null && bar.maxWidth < 380;
                    return Row(
                      children: [
                        if (widget.onMenu != null)
                          _BarButton(
                            icon: const Icon(Icons.menu_rounded),
                            tooltip: '订阅',
                            onPressed: widget.onMenu,
                          ),
                        Expanded(
                          child: _searching
                              ? CallbackShortcuts(
                                  bindings: {
                                    const SingleActivator(
                                      LogicalKeyboardKey.escape,
                                    ): _closeSearch,
                                  },
                                  child: FTextField(
                                    control: FTextFieldControl.managed(
                                      controller: _searchCtrl,
                                      onChange: (v) => _onSearchChanged(v.text),
                                    ),
                                    focusNode: _searchFocus,
                                    autofocus: true,
                                    size: FTextFieldSizeVariant.sm,
                                    hint: '搜索标题和正文…',
                                    prefixBuilder: (context, style, variants) =>
                                        FTextField.prefixIconBuilder(
                                          context,
                                          style,
                                          variants,
                                          context.theme.icons.search(context),
                                        ),
                                    suffixBuilder: (context, style, variants) =>
                                        Padding(
                                          padding: style.clearButtonPadding,
                                          child: FButton.icon(
                                            onPress: _closeSearch,
                                            variant: FButtonVariant.ghost,
                                            size: FButtonSizeVariant.xs,
                                            style: style.clearButtonStyle,
                                            semanticsLabel: '关闭搜索',
                                            child: context.theme.icons.x(
                                              context,
                                            ),
                                          ),
                                        ),
                                  ),
                                )
                              : GestureDetector(
                                  // 双击标题区域回到顶部；右侧按钮不算在内
                                  onDoubleTap: _scrollToTop,
                                  behavior: HitTestBehavior.opaque,
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.baseline,
                                    textBaseline: TextBaseline.alphabetic,
                                    children: [
                                      Flexible(
                                        child: Text(
                                          feedTitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: tight ? 16 : 17,
                                            fontWeight: FontWeight.w700,
                                            letterSpacing: -0.2,
                                            color: p.text,
                                          ),
                                        ),
                                      ),
                                      if (articles.value case final page?)
                                        if (page.total > 0)
                                          Padding(
                                            padding: const EdgeInsets.only(
                                              left: 8,
                                            ),
                                            child: Text(
                                              '${page.total}',
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w500,
                                                color: p.muted,
                                              ),
                                            ),
                                          ),
                                    ],
                                  ),
                                ),
                        ),
                        if (!_searching) ...[
                          _BarButton(
                            icon: context.theme.icons.search(context),
                            tooltip: '搜索',
                            onPressed: () => setState(() => _searching = true),
                          ),
                          _BarButton(
                            key: const ValueKey('date-filter-button'),
                            icon: context.theme.icons.calendar(context),
                            color: dateFilter.isActive ? p.accent : null,
                            tooltip: dateFilter.isActive
                                ? '按日期筛选：${dateFilter.label}'
                                : '按日期筛选',
                            onPressed: () => showDateFilterDialog(context),
                          ),
                          if (tight)
                            _OverflowActions(
                              feedId: sel.feedId,
                              folder: sel.folder,
                              onMarkAllRead: _markAllRead,
                            )
                          else ...[
                            _RefreshButton(
                              feedId: sel.feedId,
                              folder: sel.folder,
                              label: sel.feedId != null
                                  ? '更新此订阅'
                                  : (sel.folder != null ? '更新此文件夹' : '更新全部'),
                            ),
                            _BarButton(
                              icon: context.theme.icons.check(context),
                              tooltip: '全部标为已读',
                              onPressed: _markAllRead,
                            ),
                          ],
                        ],
                      ],
                    );
                  },
                ),
              ),
            ),
            FDivider(
              style: FDividerStyle(color: p.border, padding: EdgeInsets.zero),
            ),
            // 正在按日期筛选：显示当前范围，点击可改，右边一键清除
            if (dateFilter.isActive)
              Container(
                key: const ValueKey('date-filter-bar'),
                height: 36,
                padding: const EdgeInsets.only(left: 14, right: 4),
                decoration: BoxDecoration(
                  color: p.surfaceAlt,
                  border: Border(bottom: BorderSide(color: p.border)),
                ),
                child: Row(
                  children: [
                    IconTheme(
                      data: IconThemeData(size: 14, color: p.accent),
                      child: context.theme.icons.calendar(context),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: FTappable(
                        behavior: HitTestBehavior.opaque,
                        style: FTappableStyle(motion: FTappableMotion.none),
                        onPress: () => showDateFilterDialog(context),
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                dateFilter.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: p.text,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Icon(Icons.edit_outlined, size: 13, color: p.muted),
                          ],
                        ),
                      ),
                    ),
                    FButton(
                      key: const ValueKey('date-filter-clear'),
                      variant: FButtonVariant.ghost,
                      size: FButtonSizeVariant.xs,
                      onPress: () =>
                          ref.read(dateFilterProvider.notifier).clear(),
                      child: Text(
                        '清除',
                        style: TextStyle(fontSize: 12, color: p.accent),
                      ),
                    ),
                  ],
                ),
              ),
            // 已有列表时重新查询（换订阅/搜索/刷新）：保留旧列表，只在顶部走一条细进度
            if (articles.isLoading && articles.hasValue)
              SizedBox(
                width: double.infinity,
                height: 2,
                child: FProgress(
                  style: FProgressStyle(
                    trackDecoration: BoxDecoration(color: p.surfaceAlt),
                    fillDecoration: BoxDecoration(color: p.accent),
                    constraints: const BoxConstraints.tightFor(height: 2),
                  ),
                ),
              ),
            Expanded(
              child: articles.when(
                skipLoadingOnReload: true,
                loading: () => Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: FCircularProgress(
                      style: FCircularProgressStyle(
                        iconStyle: IconThemeData(color: p.muted, size: 22),
                      ),
                    ),
                  ),
                ),
                error: (e, _) => _ForuiRefresh(
                  onRefresh: _pullRefresh,
                  child: LayoutBuilder(
                    builder: (ctx, box) => SingleChildScrollView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      child: SizedBox(
                        height: box.maxHeight,
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '加载失败：$e',
                                  style: TextStyle(color: p.accent),
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: 12),
                                FButton(
                                  variant: FButtonVariant.ghost,
                                  size: FButtonSizeVariant.sm,
                                  onPress: () =>
                                      ref.invalidate(articlesProvider),
                                  prefix: Icon(
                                    Icons.refresh_rounded,
                                    size: 16,
                                    color: p.accent,
                                  ),
                                  child: Text(
                                    '重试',
                                    style: TextStyle(color: p.accent),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                data: (page) {
                  final list = page.items;
                  if (list.isEmpty) {
                    // 空列表也要能下拉：套一个可滚动的满高容器
                    return _ForuiRefresh(
                      onRefresh: _pullRefresh,
                      child: LayoutBuilder(
                        builder: (ctx, box) => SingleChildScrollView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          child: SizedBox(
                            height: box.maxHeight,
                            child: _EmptyState(
                              searching: q.isNotEmpty,
                              dateFiltered: dateFilter.isActive,
                              filter: sel.filter,
                              hasFeeds: feeds.isNotEmpty,
                            ),
                          ),
                        ),
                      ),
                    );
                  }
                  // 底部挂一个哨兵：它被构建出来就说明滚到底了，顺手取下一页。
                  // ListView 本身只构建可见范围内的 item，文章再多也不占内存。
                  // 按日期聚合：标题行 + 文章行平铺，跨页的同一天会合并
                  final rows = buildDayRows(list);
                  final itemCount = rows.length + (page.hasMore ? 1 : 0);
                  return _ForuiRefresh(
                    onRefresh: _pullRefresh,
                    child: Stack(
                      children: [
                        // 选中高亮层垫在列表下面，由它统一画选中底色和左侧
                        // 3px 竖线：选中行变化时整块从旧行滑到新行（弹簧），
                        // 行自己的 hover/pressed 叠加仍画在上面
                        Positioned.fill(
                          child: IgnorePointer(
                            child: _SelectionHighlight(
                              selectedId: widget.selectedId,
                              registry: _rowBoxes,
                              scroll: _scrollCtrl,
                              tint: Color.alphaBlend(
                                p.accent.withValues(alpha: 0.12),
                                p.surface,
                              ),
                              accent: p.accent,
                            ),
                          ),
                        ),
                        ListView.builder(
                          controller: _scrollCtrl,
                          physics: const AlwaysScrollableScrollPhysics(),
                          itemCount: itemCount,
                          scrollCacheExtent: const ScrollCacheExtent.pixels(
                            600,
                          ),
                          itemBuilder: (ctx, i) {
                            if (i >= rows.length) {
                              return const _LoadMoreSentinel();
                            }
                            final row = rows[i];
                            return switch (row) {
                              DayHeaderRow() => _DayHeader(
                                key: ValueKey('day:${row.key}'),
                                label: row.label,
                              ),
                              ArticleRow(:final article) => Column(
                                key: ValueKey(article.id),
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _RowBoxProbe(
                                    id: article.id,
                                    registry: _rowBoxes,
                                    child: _ArticleTile(
                                      article: article,
                                      selected: article.id == widget.selectedId,
                                      onTap: () => widget.onOpen(article),
                                      onVisible: _onTileVisible,
                                      onSeen: _onTileSeen,
                                      onLayout: _onTileLayout,
                                    ),
                                  ),
                                  FDivider(
                                    style: FDividerStyle(
                                      color: p.border,
                                      padding: EdgeInsets.zero,
                                    ),
                                  ),
                                ],
                              ),
                            };
                          },
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
    // 正常应用里由 app.dart 的 FTheme 提供；单独在测试/嵌入场景使用时兜底一层，
    // 免得 Forui 控件拿不到 FTheme 的 accessibility/adaptive scope。
    if (context.findAncestorWidgetOfExactType<FTheme>() != null) return content;
    return FTheme(data: buildForuiTheme(p), child: content);
  }
}

class _ArticleTile extends ConsumerStatefulWidget {
  const _ArticleTile({
    required this.article,
    required this.selected,
    required this.onTap,
    this.onVisible,
    this.onSeen,
    this.onLayout,
  });

  final Article article;
  final bool selected;
  final VoidCallback onTap;

  /// 这一行真的显示在屏幕上时回调（补翻列表译文用）
  final ValueChanged<int>? onVisible;

  /// 这一行被「看过」时回调（鼠标停留），用来标已读
  final ValueChanged<int>? onSeen;

  /// 可见性变化时上报位置（null = 离开视口），列表据此按从上到下的顺序标已读
  final void Function(int id, double? top)? onLayout;

  @override
  ConsumerState<_ArticleTile> createState() => _ArticleTileState();
}

class _ArticleTileState extends ConsumerState<_ArticleTile> {
  ScrollPosition? _position;
  Timer? _scrollSettle;

  /// 鼠标停留多久算「看过了」
  static const _hoverDwell = Duration(milliseconds: 400);
  bool _onScreen = false;
  Timer? _seenTimer;

  @override
  void initState() {
    super.initState();
    if (widget.selected) _ensureVisible();
    _notifyVisible();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 列表会预构建屏幕外的一段，这些行滚进视野时不会重建，
    // 所以还得跟着滚动位置重新判断一次「现在看得见了没」
    final position = Scrollable.maybeOf(context)?.position;
    if (position != _position) {
      _position?.removeListener(_onScroll);
      _position = position;
      _position?.addListener(_onScroll);
    }
  }

  /// 滚动过程中不停判断太浪费，停下来再算
  void _onScroll() {
    _scrollSettle?.cancel();
    _scrollSettle = Timer(const Duration(milliseconds: 150), _notifyVisible);
  }

  @override
  void didUpdateWidget(covariant _ArticleTile old) {
    super.didUpdateWidget(old);
    // 键盘上下移动时，把新选中的那行滚进视野
    if (widget.selected && !old.selected) _ensureVisible();
    _notifyVisible();
  }

  @override
  void dispose() {
    widget.onLayout?.call(widget.article.id, null);
    _position?.removeListener(_onScroll);
    _scrollSettle?.cancel();
    _seenTimer?.cancel();
    super.dispose();
  }

  /// 构建出来不等于看得到（ListView 会预构建屏幕外的一小段），真正在屏幕里才算
  void _notifyVisible() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box = context.findRenderObject() as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) return;
      final top = box.localToGlobal(Offset.zero).dy;
      final bottom = top + box.size.height;
      final screen = MediaQuery.sizeOf(context).height;
      final visible = bottom > 0 && top < screen;
      widget.onLayout?.call(widget.article.id, visible ? top : null);
      if (!visible) return;
      // 顺手把「可见但还没译文」的行报给列表，补翻用
      if (widget.onVisible != null && (widget.article.titleTr ?? '').isEmpty) {
        widget.onVisible!(widget.article.id);
      }
    });
  }

  void _markSeen() {
    if (!mounted || !_onScreen) return;
    widget.onSeen?.call(widget.article.id);
  }

  void _ensureVisible() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box = context.findRenderObject() as RenderBox?;
      if (box == null || !box.attached) return;
      final scrollable = Scrollable.maybeOf(context);
      if (scrollable == null) return;
      final position = scrollable.position;
      final viewport = RenderAbstractViewport.of(box);
      final top = viewport.getOffsetToReveal(box, 0).offset;
      final bottom = top + box.size.height;
      final visibleTop = position.pixels;
      final visibleBottom = visibleTop + position.viewportDimension;
      // 只在这行确实看不见的时候才滚，避免鼠标点选时列表乱跳
      if (top < visibleTop || bottom > visibleBottom) {
        Scrollable.ensureVisible(
          context,
          alignment: 0.5,
          duration: Motion.row,
          curve: Motion.easeOut,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final a = widget.article;
    // 逐条对应：这篇当前是不是在看译文，由它自己的 view_mode 决定
    final showingTr = a.viewMode != 'original';
    final hasTitleTr = showingTr && (a.titleTr?.isNotEmpty ?? false);
    final snippet = (showingTr && (a.snippetTr?.isNotEmpty ?? false))
        ? a.snippetTr!
        : ((a.snippet?.isNotEmpty ?? false)
              ? a.snippet!
              : stripHtml(a.summaryHtml));

    // 每篇都带所属订阅的小图标，来源是 feeds 里缓存的 icon_url / site_url
    final feed = ref
        .watch(feedsProvider)
        .where((f) => f.id == a.feedId)
        .firstOrNull;

    // 高亮交给 FTappable 的 hover/pressed 状态 + AnimatedContainer 过渡，
    // 不让每个 tile 自己维护一份 State —— 否则列表滚动复用元素时高亮会串行
    return MouseRegion(
      onEnter: (_) {
        _onScreen = true;
        _seenTimer?.cancel();
        _seenTimer = Timer(_hoverDwell, _markSeen);
      },
      onExit: (_) {
        _seenTimer?.cancel();
      },
      // 桌面习惯：中键直接在浏览器里打开
      child: Listener(
        onPointerDown: (e) {
          if (e.buttons == kMiddleMouseButton) _openInBrowser();
        },
        child: FTappable(
          behavior: HitTestBehavior.opaque,
          style: FTappableStyle(motion: FTappableMotion.none),
          onPress: widget.onTap,
          onSecondaryPressDown: (d) => _showContextMenu(d.globalPosition),
          onLongPress: () => _showContextMenu(),
          builder: (context, variants, child) {
            final hovered = variants.contains(FTappableVariant.hovered);
            final pressed = variants.contains(FTappableVariant.pressed);
            // 选中底色和左侧指示条由列表层面的高亮层统一画（见 _SelectionHighlight），
            // 这里只留 hover/pressed 叠加：叠在高亮层上面，颜色混合结果和以前一致
            final overlay = pressed
                ? p.accent.withValues(alpha: 0.07)
                : hovered
                ? p.accent.withValues(alpha: 0.045)
                : Colors.transparent;
            return AnimatedContainer(
              duration: Motion.hover,
              curve: Motion.colorEase,
              decoration: BoxDecoration(color: overlay),
              child: child,
            );
          },
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (!a.read)
                      Container(
                        width: 6,
                        height: 6,
                        margin: const EdgeInsets.only(right: 6),
                        decoration: BoxDecoration(
                          color: p.accent,
                          shape: BoxShape.circle,
                        ),
                      ),
                    if (feed != null &&
                        ((feed.iconUrl ?? '').isNotEmpty ||
                            (feed.siteUrl ?? '').isNotEmpty)) ...[
                      FeedAvatar(
                        url: feed.iconUrl,
                        title: a.feedTitle,
                        siteUrl: feed.siteUrl,
                        size: 12,
                      ),
                      const SizedBox(width: 5),
                    ],
                    Expanded(
                      child: Text(
                        a.feedTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: p.muted,
                          letterSpacing: 0.1,
                        ),
                      ),
                    ),
                    // 收藏星标和时间放在同一个右对齐的小块里，紧贴着排：
                    // 之前星标在固定 64 宽的独立盒子里、时间又右对齐，
                    // 时间一短（比如「刚刚」）中间就空出一截，看着像多了个空格
                    SizedBox(
                      height: 16,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (a.starred) ...[
                            Icon(Icons.star_rounded, size: 12, color: p.accent),
                            const SizedBox(width: 4),
                          ],
                          Text(
                            relativeTime(a.published),
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(fontSize: 11, color: p.muted),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                // 状态标记都在上面那行元信息里（左：未读点；右：收藏星），
                // 标题保持左对齐、不加前缀，行内也不放收藏/已读按钮。
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        hasTitleTr ? a.titleTr! : a.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          height: 1.35,
                          letterSpacing: -0.1,
                          fontWeight: a.read
                              ? FontWeight.w400
                              : FontWeight.w600,
                          // 已读不再靠「降透明度」压灰（散光看着就糊），
                          // 换成实色次级字色，靠字重 + 明度差分层，对比度仍有 7:1
                          color: a.read ? p.muted : p.text,
                        ),
                      ),
                    ),
                  ],
                ),
                // 有译文时把原文带上一行，跟阅读页的双语对照对上
                if (hasTitleTr) ...[
                  const SizedBox(height: 2),
                  Text(
                    a.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.4,
                      color: p.muted,
                    ),
                  ),
                ],
                if (snippet.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    snippet,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.5,
                      color: p.muted,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------- 行内操作

  void _toggleRead() {
    final a = widget.article;
    final notifier = ref.read(articlesProvider.notifier);
    ref.read(dbProvider).markRead(a.id, !a.read);
    if (a.read) {
      // 手动标未读：告诉自动已读绕开这篇（还要用在行没离开视野的时候）
      notifier.keepUnread(a.id);
    } else {
      notifier.releaseKeepUnread(a.id);
    }
    notifier.applyRead(a.id, read: !a.read);
    ref.read(feedsProvider.notifier).reload();
  }

  void _toggleStar() {
    final a = widget.article;
    ref.read(dbProvider).setStarred(a.id, !a.starred);
    ref
        .read(articlesProvider.notifier)
        .applyUpdated(a.copyWith(starred: !a.starred));
  }

  void _openInBrowser() {
    final url = widget.article.url;
    if (url == null || url.isEmpty) return;
    unawaited(openInExternalBrowser(url));
  }

  void _copyLink() {
    final url = widget.article.url;
    if (url == null || url.isEmpty) return;
    Clipboard.setData(ClipboardData(text: url));
    showNotice(context, '链接已复制', duration: const Duration(seconds: 2));
  }

  Future<void> _share() => shareArticleWithNotice(context, widget.article);

  /// 桌面端右键 / 移动端长按：同一套动作，桌面弹菜单，手机弹底部面板
  void _showContextMenu([Offset? position]) {
    final a = widget.article;
    final hasLink = (a.url ?? '').isNotEmpty;
    showMenuOrSheet(context, position, [
      MenuEntry(
        icon: Icons.chrome_reader_mode_outlined,
        label: '打开',
        onTap: widget.onTap,
      ),
      MenuEntry(
        icon: a.read ? Icons.mark_email_unread_outlined : Icons.done_rounded,
        label: a.read ? '标为未读' : '标为已读',
        onTap: _toggleRead,
      ),
      MenuEntry(
        icon: a.starred ? Icons.star_rounded : Icons.star_border_rounded,
        label: a.starred ? '取消收藏' : '收藏',
        onTap: _toggleStar,
      ),
      MenuEntry(icon: Icons.share_rounded, label: '分享', onTap: _share),
      if (hasLink) ...[
        if (embeddedWebViewSupported)
          MenuEntry(
            icon: Icons.auto_stories_outlined,
            label: '内嵌阅读',
            onTap: () => openWebPage(context, url: a.url!, title: a.title),
          ),
        MenuEntry(icon: Icons.link_rounded, label: '复制链接', onTap: _copyLink),
        MenuEntry(
          icon: Icons.open_in_browser_rounded,
          label: '在浏览器打开',
          onTap: _openInBrowser,
        ),
      ],
      MenuEntry(
        icon: Icons.sync_rounded,
        label: '更新此订阅',
        onTap: () =>
            ref.read(syncProvider.notifier).refreshScope(feedId: a.feedId),
      ),
    ], sheetTitle: a.title);
  }
}

/// 行 id → 当前挂载的行 RenderBox。行销毁/离开缓存区时自己注销，
/// 高亮层只在真正取得到 RenderBox 时才画（旧行不可见/未构建也不报错）。
///
/// 登记/注销时 [notifyListeners]：行被回收或重建（滚动位置没变）时
/// 高亮层也能重绘，不会留旧位置或缺失。
class _RowBoxRegistry extends ChangeNotifier {
  final _boxes = <int, RenderBox>{};
  bool _disposed = false;

  void put(int id, RenderBox box) {
    if (identical(_boxes[id], box)) return;
    _boxes[id] = box;
    _notify();
  }

  void remove(int id, RenderBox box) {
    if (!identical(_boxes[id], box)) return;
    _boxes.remove(id);
    _notify();
  }

  RenderBox? operator [](int id) => _boxes[id];

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _boxes.clear();
    super.dispose();
  }
}

/// 把行自己的 RenderBox 登记到 [_RowBoxRegistry]（不改键、不改布局，
/// 只在 attach/detach 时登记/注销）。
class _RowBoxProbe extends SingleChildRenderObjectWidget {
  const _RowBoxProbe({
    required this.id,
    required this.registry,
    required super.child,
  });

  final int id;
  final _RowBoxRegistry registry;

  @override
  _RenderRowBoxProbe createRenderObject(BuildContext context) =>
      _RenderRowBoxProbe(id, registry);

  @override
  void updateRenderObject(BuildContext context, _RenderRowBoxProbe renderObject) {
    renderObject.update(id: id, registry: registry);
  }
}

class _RenderRowBoxProbe extends RenderProxyBox {
  _RenderRowBoxProbe(this._id, this._registry);

  int _id;
  _RowBoxRegistry _registry;

  void update({required int id, required _RowBoxRegistry registry}) {
    if (identical(_registry, registry) && _id == id) return;
    if (attached) _registry.remove(_id, this);
    _id = id;
    _registry = registry;
    if (attached) _registry.put(_id, this);
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _registry.put(_id, this);
  }

  @override
  void detach() {
    _registry.remove(_id, this);
    super.detach();
  }
}

/// 选中行当前在内容坐标（滚动坐标系）里的矩形（只取纵向，宽度用视口宽）：
/// 位置不随 pixels 变，所以滚动时高亮天然紧贴行、不会被弹簧拖后。
/// 行未构建/不在视口树上时返回 null。
Rect? _rowContentRect(int? id, _RowBoxRegistry registry) {
  if (id == null) return null;
  final box = registry[id];
  if (box == null || !box.attached || !box.hasSize) return null;
  final viewport = RenderAbstractViewport.maybeOf(box);
  if (viewport == null) return null;
  return Rect.fromLTWH(
    0,
    viewport.getOffsetToReveal(box, 0).offset,
    0,
    box.size.height,
  );
}

/// 列表层面的单一选中高亮：背景 tint + 左侧 3px accent 竖线。
///
/// 选中行变化时整块从旧行矩形滑到新行矩形（位置 + 高度都插值），
/// 曲线用 [Motion.slideSpring]，时长 [Motion.slideDuration]；
/// 首次选中 / 旧位置不可见时改为 [Motion.easeOut] 淡入（[Motion.normal]）。
/// 插值在内容坐标里做，所以动画过程中列表滚动高亮也紧贴选中行。
class _SelectionHighlight extends StatefulWidget {
  const _SelectionHighlight({
    required this.selectedId,
    required this.registry,
    required this.scroll,
    required this.tint,
    required this.accent,
  });

  final int? selectedId;
  final _RowBoxRegistry registry;
  final ScrollController scroll;
  final Color tint;
  final Color accent;

  @override
  State<_SelectionHighlight> createState() => _SelectionHighlightState();
}

class _SelectionHighlightState extends State<_SelectionHighlight>
    with SingleTickerProviderStateMixin {
  /// 滑动：Magpie nav highlight 的弹簧（response .42s / damping .84 采样）
  static const _slideDuration = Motion.slideDuration;

  /// 淡入：行选中级别过渡
  static const _fadeDuration = Motion.normal;

  late final AnimationController _ctrl;
  late Listenable _repaint;

  /// 滑动起点（内容坐标）；null = 淡入或静止
  Rect? _from;
  bool _fadeIn = false;
  bool _animating = false;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: _slideDuration)
      ..addStatusListener((status) {
        if (status != AnimationStatus.completed) return;
        _animating = false;
        _from = null;
        _fadeIn = false;
      });
    _repaint = Listenable.merge([_ctrl, widget.scroll, widget.registry]);
    if (widget.selectedId != null) {
      _fadeIn = true;
      _animating = true;
      _ctrl.duration = _fadeDuration;
      _ctrl.forward(from: 0);
    }
  }

  @override
  void didUpdateWidget(covariant _SelectionHighlight old) {
    super.didUpdateWidget(old);
    if (!identical(widget.scroll, old.scroll) ||
        !identical(widget.registry, old.registry)) {
      _repaint = Listenable.merge([_ctrl, widget.scroll, widget.registry]);
    }
    if (widget.selectedId != old.selectedId) {
      _startFor(old.selectedId, widget.selectedId);
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  /// 旧高亮此刻所在的内容坐标矩形（动画中就是当前插值位置）
  Rect? _currentRect(int? id) {
    final target = _rowContentRect(id, widget.registry);
    if (target == null) return null;
    if (_animating && !_fadeIn) {
      final from = _from;
      if (from != null) {
        return Rect.lerp(from, target, Motion.slideSpring.transform(_ctrl.value));
      }
    }
    return target;
  }

  void _startFor(int? oldId, int? newId) {
    if (newId == null) {
      _ctrl.stop();
      _animating = false;
      _fadeIn = false;
      _from = null;
      return;
    }
    final prev = _currentRect(oldId);
    final position = widget.scroll.hasClients
        ? widget.scroll.position
        : null;
    var slide = false;
    if (prev != null &&
        prev.height > 0 &&
        position != null &&
        position.hasViewportDimension) {
      // 旧高亮在可见视口里（或刚滑出去一点）才滑；否则淡入
      final top = position.pixels;
      final bottom = top + position.viewportDimension;
      slide = prev.bottom > top && prev.top < bottom;
    }
    _from = slide ? prev : null;
    _fadeIn = !slide;
    _animating = true;
    _ctrl.duration = slide ? _slideDuration : _fadeDuration;
    _ctrl.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _SelectionHighlightPainter(this),
      child: const SizedBox.expand(),
    );
  }
}

class _SelectionHighlightPainter extends CustomPainter {
  _SelectionHighlightPainter(this.state)
    : super(repaint: state._repaint);

  final _SelectionHighlightState state;

  @override
  void paint(Canvas canvas, Size size) {
    final widget = state.widget;
    // 选中行没构建（滚远了 / 被筛掉）或滚动还没挂上：不画，等它重建时
    // registry 会 notify 触发重绘（不在 paint 里改任何状态）
    final target = _rowContentRect(widget.selectedId, widget.registry);
    final position = widget.scroll.hasClients
        ? widget.scroll.position
        : null;
    if (target == null || position == null) return;
    final t = state._ctrl.value;
    final animating = state._animating;
    Rect content;
    double opacity = 1;
    if (state._fadeIn) {
      content = target;
      opacity = animating
          ? Motion.easeOut.transform(t).clamp(0.0, 1.0).toDouble()
          : 1;
    } else if (state._from case final from? when animating) {
      content = Rect.lerp(from, target, Motion.slideSpring.transform(t))!;
    } else {
      content = target;
    }
    // 换回视口坐标（宽度铺满列表）并裁剪到视口内
    final rect = Rect.fromLTWH(
      0,
      content.top - position.pixels,
      size.width,
      content.height,
    );
    final bounds = Offset.zero & size;
    if (opacity <= 0 || !rect.overlaps(bounds)) return;
    canvas.save();
    canvas.clipRect(bounds);
    canvas.drawRect(
      rect,
      Paint()..color = widget.tint.withValues(alpha: widget.tint.a * opacity),
    );
    canvas.drawRect(
      Rect.fromLTWH(rect.left, rect.top, 3, rect.height),
      Paint()..color = widget.accent.withValues(alpha: opacity),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SelectionHighlightPainter oldDelegate) =>
      true;
}

/// 下拉刷新：Forui 0.28.1 没有拉下刷新控件，手势仍借用 [RefreshIndicator.noSpinner]
/// 的滚动监听，但转圈完全换成 Forui 的 [FCircularProgress]（黑白配色）。
class _ForuiRefresh extends StatefulWidget {
  const _ForuiRefresh({required this.onRefresh, required this.child});

  final Future<void> Function() onRefresh;
  final Widget child;

  @override
  State<_ForuiRefresh> createState() => _ForuiRefreshState();
}

class _ForuiRefreshState extends State<_ForuiRefresh> {
  bool _active = false;

  void _onStatus(RefreshIndicatorStatus? status) {
    final active =
        status != null &&
        status != RefreshIndicatorStatus.done &&
        status != RefreshIndicatorStatus.canceled;
    if (active == _active || !mounted) return;
    setState(() => _active = active);
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return Stack(
      children: [
        RefreshIndicator.noSpinner(
          onRefresh: widget.onRefresh,
          onStatusChange: _onStatus,
          child: widget.child,
        ),
        if (_active)
          Positioned(
            top: 12,
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: p.surface,
                    shape: BoxShape.circle,
                    border: Border.all(color: p.border),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: FCircularProgress(
                      style: FCircularProgressStyle(
                        iconStyle: IconThemeData(color: p.accent, size: 14),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 顶栏图标按钮：比默认 IconButton 紧凑一点，窄屏能省出标题的位置
class _BarButton extends StatelessWidget {
  const _BarButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.color,
  });

  final Widget icon;
  final String tooltip;
  final VoidCallback? onPressed;

  /// 图标颜色（比如日期筛选生效时用强调色）
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return FTooltip(
      tipBuilder: (context, controller) => Text(tooltip),
      child: FButton.icon(
        onPress: onPressed,
        variant: FButtonVariant.ghost,
        size: FButtonSizeVariant.lg,
        semanticsLabel: tooltip,
        builder: (context, style, iconStyle, child) => IconTheme(
          data: iconStyle.copyWith(color: color ?? iconStyle.color, size: 20),
          child: child!,
        ),
        child: icon,
      ),
    );
  }
}

/// 窄屏下的「更多」：更新和全部已读。后台自动更新时不转圈，
/// 因为那时候用户本来就没在等
class _OverflowActions extends ConsumerWidget {
  const _OverflowActions({
    required this.feedId,
    required this.folder,
    required this.onMarkAllRead,
  });

  final int? feedId;
  final String? folder;
  final VoidCallback onMarkAllRead;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = AppColors.of(context);
    final busy = ref.watch(syncProvider).showProgress;
    final refreshLabel = feedId != null
        ? '更新此订阅'
        : (folder != null ? '更新此文件夹' : '更新全部');

    return FPopoverMenu(
      menuAnchor: Alignment.topRight,
      childAnchor: Alignment.bottomRight,
      menuBuilder: (context, controller, menu) => [
        FItemGroup(
          children: [
            FItem(
              title: Text(refreshLabel, style: const TextStyle(fontSize: 13)),
              enabled: !busy,
              onPress: () {
                unawaited(controller.hide());
                ref
                    .read(syncProvider.notifier)
                    .refreshScope(feedId: feedId, folder: folder);
              },
            ),
            FItem(
              title: const Text('全部标为已读', style: TextStyle(fontSize: 13)),
              onPress: () {
                unawaited(controller.hide());
                onMarkAllRead();
              },
            ),
          ],
        ),
      ],
      builder: (context, controller, child) => FTooltip(
        tipBuilder: (context, controller) => const Text('更多'),
        child: FButton.icon(
          onPress: controller.toggle,
          variant: FButtonVariant.ghost,
          size: FButtonSizeVariant.lg,
          semanticsLabel: '更多',
          builder: (context, style, iconStyle, child) => busy
              ? SizedBox(
                  width: 18,
                  height: 18,
                  child: FCircularProgress(
                    style: FCircularProgressStyle(
                      iconStyle: IconThemeData(color: p.muted, size: 18),
                    ),
                  ),
                )
              : IconTheme(
                  data: iconStyle.copyWith(color: p.muted, size: 20),
                  child: context.theme.icons.ellipsis(context),
                ),
        ),
      ),
    );
  }
}

/// 列表头部的更新按钮：点一下更新当前选中的订阅/文件夹，全部则更新所有
class _RefreshButton extends ConsumerWidget {
  const _RefreshButton({
    required this.feedId,
    required this.folder,
    required this.label,
  });

  final int? feedId;
  final String? folder;
  final String label;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = AppColors.of(context);
    final busy = ref.watch(syncProvider).showProgress;
    if (busy) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: SizedBox(
          width: 16,
          height: 16,
          child: FCircularProgress(
            style: FCircularProgressStyle(
              iconStyle: IconThemeData(color: p.muted, size: 16),
            ),
          ),
        ),
      );
    }
    return FTooltip(
      tipBuilder: (context, controller) => Text(label),
      child: FButton.icon(
        onPress: () => ref
            .read(syncProvider.notifier)
            .refreshScope(feedId: feedId, folder: folder),
        variant: FButtonVariant.ghost,
        size: FButtonSizeVariant.lg,
        semanticsLabel: label,
        builder: (context, style, iconStyle, child) =>
            IconTheme(data: iconStyle.copyWith(size: 18), child: child!),
        child: const Icon(Icons.sync_rounded),
      ),
    );
  }
}

class _DayHeader extends StatelessWidget {
  const _DayHeader({super.key, required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return Container(
      width: double.infinity,
      color: p.bg,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11.5,
          letterSpacing: 0.6,
          fontWeight: FontWeight.w700,
          color: p.muted,
        ),
      ),
    );
  }
}

class _LoadMoreSentinel extends ConsumerWidget {
  const _LoadMoreSentinel();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = AppColors.of(context);
    // 构建即触发（一帧之后，避免在 build 期间改 provider）
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(articlesProvider.notifier).loadMore();
    });
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 22),
      child: Center(
        child: SizedBox(
          width: 16,
          height: 16,
          child: FCircularProgress(
            style: FCircularProgressStyle(
              iconStyle: IconThemeData(color: p.muted, size: 16),
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyState extends ConsumerWidget {
  const _EmptyState({
    required this.searching,
    required this.filter,
    required this.hasFeeds,
    this.dateFiltered = false,
  });

  final bool searching;
  final bool dateFiltered;
  final FeedFilter filter;
  final bool hasFeeds;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = AppColors.of(context);
    final (title, subtitle) = searching
        ? ('没搜到', '换个关键词试试')
        : dateFiltered
        ? ('这段时间没有文章', '换个日期，或者点上面的「清除」看全部')
        : !hasFeeds
        ? ('还没有订阅', '点左下角的「添加订阅」，把 RSS 地址粘进来')
        : filter == FeedFilter.unread
        ? ('全部读完了', '新文章会在下次刷新时出现')
        : filter == FeedFilter.starred
        ? ('还没有收藏', '在阅读页点星标就能收藏')
        : ('这里还是空的', '刷新一下试试');

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.auto_stories_outlined, size: 34, color: p.border),
            const SizedBox(height: 14),
            Text(
              title,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: p.text,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, height: 1.6, color: p.muted),
            ),
            if (!hasFeeds) ...[
              const SizedBox(height: 16),
              FButton(
                variant: FButtonVariant.secondary,
                size: FButtonSizeVariant.sm,
                onPress: () => showAddFeedDialog(context, ref),
                child: const Text('添加订阅'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
