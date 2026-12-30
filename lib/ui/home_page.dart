import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/models.dart';
import '../data/schedule.dart';
import '../state/providers.dart';
import '../theme.dart';
import 'motion.dart';
import 'add_feed_dialog.dart';
import 'notice.dart';
import 'vim_keys.dart';
import 'article_list.dart';
import 'reader_view.dart';
import 'sidebar.dart';

class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key});

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage>
    with SingleTickerProviderStateMixin {
  static const _drawerWidth = 264.0;

  int? _selectedId;
  late final AnimationController _drawerController;
  bool _drawerOpen = false;
  double _drawerDragStartProgress = 0;
  double _drawerDragDx = 0;
  double _drawerPanelSwipeDx = 0;

  final _listFocus = FocusNode(debugLabel: 'list');

  // gg 连按检测
  bool _ggPending = false;
  DateTime _lastGAt = DateTime.fromMillisecondsSinceEpoch(0);

  Timer? _autoTimer;

  /// 已经消费过的「点通知跳最新文章」请求计数
  int _handledOpenLatest = 0;

  /// 窄屏列表区右滑打开侧边栏的累计位移。
  /// Android 手势导航会把左边缘滑动吞成系统返回，所以任意位置右滑都能拉出抽屉；
  /// 在输入框里选文字时不触发。
  double _drawerSwipeDx = 0;
  bool _drawerSwipeEnabled = false;

  /// 独立的 40px 左缘拉出热区状态（不受 _isTyping 限制）。
  double _edgeSwipeDx = 0;
  bool _edgeSwipeActive = false;

  void _onDrawerSwipeStart(DragStartDetails _) {
    _drawerSwipeDx = 0;
    _drawerSwipeEnabled = !_isTyping();
    if (_drawerSwipeEnabled) _beginDrawerDrag();
  }

  void _onDrawerSwipeUpdate(DragUpdateDetails d) {
    if (!_drawerSwipeEnabled) return;
    _drawerSwipeDx += d.delta.dx;
    _updateDrawerDrag(_drawerSwipeDx);
  }

  void _onDrawerSwipeEnd(DragEndDetails d) {
    if (!_drawerSwipeEnabled) return;
    _drawerSwipeEnabled = false;
    _endDrawerDrag(d.primaryVelocity ?? 0);
  }

  void _onDrawerSwipeCancel() {
    if (!_drawerSwipeEnabled) return;
    _drawerSwipeEnabled = false;
    _endDrawerDrag(0);
  }

  void _onEdgeDragStart(DragStartDetails _) {
    _edgeSwipeDx = 0;
    _edgeSwipeActive = true;
    _beginDrawerDrag();
  }

  void _onEdgeDragUpdate(DragUpdateDetails d) {
    if (!_edgeSwipeActive) return;
    _edgeSwipeDx += d.delta.dx;
    _updateDrawerDrag(_edgeSwipeDx);
  }

  void _onEdgeDragEnd(DragEndDetails d) {
    if (!_edgeSwipeActive) return;
    _edgeSwipeActive = false;
    _endDrawerDrag(d.primaryVelocity ?? 0);
  }

  void _onEdgeDragCancel() {
    if (!_edgeSwipeActive) return;
    _edgeSwipeActive = false;
    _endDrawerDrag(0);
  }

  /// 开始跟手拖动：记住起点，停掉进行中的收尾动画。
  void _beginDrawerDrag() {
    _drawerDragStartProgress = _drawerController.value;
    _drawerDragDx = 0;
    _drawerController.stop();
  }

  /// 拖动中让抽屉连续跟随手指位移。
  void _updateDrawerDrag(double dx) {
    _drawerDragDx = dx;
    final progress = (_drawerDragStartProgress + dx / _drawerWidth)
        .clamp(0.0, 1.0);
    _drawerController.value = progress;
    final visible = progress > 0;
    if (visible != _drawerOpen) {
      setState(() => _drawerOpen = visible);
    }
  }

  /// 松手：按速度 / 位移阈值决定开合，再用 Motion token 收尾。
  void _endDrawerDrag(double velocity) {
    final progress = _drawerController.value;
    final bool open;
    if (velocity > 450) {
      open = true;
    } else if (velocity < -450) {
      open = false;
    } else if (_drawerDragDx > 48) {
      open = true;
    } else if (_drawerDragDx < -48) {
      open = false;
    } else {
      open = progress >= 0.5;
    }
    _drawerDragDx = 0;
    if (_drawerOpen != open) {
      setState(() => _drawerOpen = open);
    }
    _settleDrawer(open: open);
  }

  void _settleDrawer({required bool open}) {
    if (open) {
      _drawerController.animateTo(
        1,
        duration: Motion.normal,
        curve: Motion.ease,
      );
    } else {
      _drawerController.animateTo(
        0,
        duration: Motion.row,
        curve: Motion.iosEase,
      );
    }
  }

  void _openDrawer() {
    if (_drawerOpen) return;
    setState(() => _drawerOpen = true);
    _settleDrawer(open: true);
  }

  void _closeDrawer() {
    if (!_drawerOpen) return;
    setState(() => _drawerOpen = false);
    _settleDrawer(open: false);
  }

  void _onDrawerPanelSwipeStart(DragStartDetails _) {
    _drawerPanelSwipeDx = 0;
    _beginDrawerDrag();
  }

  void _onDrawerPanelSwipeUpdate(DragUpdateDetails d) {
    _drawerPanelSwipeDx += d.delta.dx;
    _updateDrawerDrag(_drawerPanelSwipeDx);
  }

  void _onDrawerPanelSwipeEnd(DragEndDetails d) {
    _drawerPanelSwipeDx = 0;
    _endDrawerDrag(d.primaryVelocity ?? 0);
  }

  void _onDrawerPanelSwipeCancel() {
    _drawerPanelSwipeDx = 0;
    _endDrawerDrag(0);
  }

  void _scheduleCloseDrawer() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _drawerOpen) _closeDrawer();
    });
  }

  @override
  void initState() {
    super.initState();
    _drawerController = AnimationController(
      vsync: this,
      duration: Motion.normal,
      reverseDuration: Motion.row,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshOnLaunch();
      _startAutoRefresh();
      // 正在刷新就等刷新完再生日报（监听 syncProvider 里会触发），
      // 免得刚拉回来的新文章没被算进去
      if (!ref.read(syncProvider).refreshing) _maybeAutoDigest();
      _openLatestFromRequest();
    });
  }

  /// 每分钟看一眼有没有到点。用轮询而不是长 Timer 的原因：
  /// 改间隔设置后立刻生效，不用重建定时器。
  void _startAutoRefresh() {
    _autoTimer?.cancel();
    _autoTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      _maybeAutoRefresh();
      _maybeAutoDigest();
    });
  }

  /// 开了「自动生成 AI 日报」时，今天有文章且还没生成过就生成一份。
  /// 每次启动只尝试一天一次，失败不会每分钟反复烧额度。
  void _maybeAutoDigest() {
    if (!mounted) return;
    if (!ref.read(settingsProvider).aiDigestAuto) return;
    unawaited(ref.read(aiDigestProvider.notifier).autoGenerateToday());
  }

  /// 首次进入应用不等更新间隔，直接把所有订阅拉一遍；用户能看见转圈，
  /// 立刻知道当前内容是不是最新。
  ///
  /// 这一次失败不弹提示：刚打开应用时网络常常还没连上，一进来就顶一条
  /// 「N 个源更新失败」很吵；失败的源在列表行上仍有标记。
  void _refreshOnLaunch() {
    if (!mounted) return;
    if (ref.read(syncProvider).refreshing) return;
    if (ref.read(dbProvider).feeds().isEmpty) return;
    ref.read(syncProvider.notifier).refreshAll(reportFailure: false);
  }

  /// 每个订阅可以有自己的更新间隔：到期的那些才去拉。
  /// 跟随全局的用全局间隔；全局设成「只手动」时，只在订阅单独设了间隔时才更新。
  void _maybeAutoRefresh() {
    if (!mounted) return;
    if (ref.read(syncProvider).refreshing) return;

    final due = dueFeeds(
      feeds: ref.read(dbProvider).feeds(),
      globalMinutes: ref.read(refreshIntervalProvider),
      nowMs: DateTime.now().millisecondsSinceEpoch,
    );
    if (due.isEmpty) return;
    ref.read(syncProvider.notifier).refreshFeeds(due, quiet: true);
  }

  @override
  void dispose() {
    _drawerController.dispose();
    _autoTimer?.cancel();
    super.dispose();
  }

  void _open(Article a) {
    setState(() => _selectedId = a.id);
    // 只改这一行的已读状态，不整页重查（重查会闪一下 loading，感觉卡顿）
    ref.read(articlesProvider.notifier).applyRead(a.id, read: true);
    // 侧栏的未读数跟着实时减一
    ref.read(feedsProvider.notifier).reload();
  }

  /// 点通知：跳到最新那篇文章。三栏布局直接选中预览，窄屏/双栏推开阅读页。
  void _openLatestFromRequest() {
    final gen = ref.read(openLatestRequestProvider);
    if (gen <= _handledOpenLatest) return;
    _handledOpenLatest = gen;
    final a = ref.read(dbProvider).latestArticle();
    if (a == null) return;
    _open(a);
    if (MediaQuery.sizeOf(context).width < 1080) _pushReader(a.id);
  }

  /// 打开 + 推进阅读页（窄屏/双栏用），顺带把已读状态就地更新
  void _openAndPush(Article a) {
    _open(a);
    _pushReader(a.id);
  }

  /// 手机上左右划屏切文章：桌面预览不需要
  bool get _swipeBetweenArticles =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  /// 阅读页路由。[from] 表示从哪边滑进来：1 = 从右（下一篇），-1 = 从左（上一篇）。
  /// 默认的那套上下滑动画看不出方向，划屏切文章时很容易懵。
  Route<void> _readerRoute(int id, {int from = 1, bool fromSwipe = false}) {
    final swipe = _swipeBetweenArticles;
    final items = ref.read(articlesProvider).asData?.value.items ?? const [];
    final idx = items.indexWhere((a) => a.id == id);
    final canPrev = swipe && idx > 0;
    final canNext = swipe && idx >= 0 && idx < items.length - 1;
    final prevTitle = canPrev ? items[idx - 1].title : null;
    final nextTitle = canNext ? items[idx + 1].title : null;
    final prevId = canPrev ? items[idx - 1].id : null;
    final nextId = canNext ? items[idx + 1].id : null;
    return PageRouteBuilder<void>(
      // 划屏切换时旧页下面已经露出真实下一页，直接替换，别淡入露出底色
      transitionDuration: fromSwipe ? Duration.zero : Motion.normal,
      reverseTransitionDuration: Motion.row,
      pageBuilder: (context, animation, secondary) => FScaffold(
        childPad: false,
        child: Material(
          color: AppColors.of(context).surface,
          child: SafeArea(
            child: ReaderView(
              articleId: id,
              onBack: () => Navigator.of(context).pop(),
              onPrevious: canPrev ? () => _openNeighbour(id, -1) : null,
              onNext: canNext ? () => _openNeighbour(id, 1) : null,
              previousTitle: prevTitle,
              nextTitle: nextTitle,
              previousArticleId: prevId,
              nextArticleId: nextId,
              animateIn: !fromSwipe,
            ),
          ),
        ),
      ),
      transitionsBuilder: (context, animation, secondary, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Motion.ease,
          reverseCurve: Motion.iosEase,
        );
        // 划屏切换时下面已经预渲染了真实下一页，直接无缝替换
        if (fromSwipe) return child;
        return FadeTransition(
          opacity: curved,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: Offset(from >= 0 ? 1 : -1, 0),
              end: Offset.zero,
            ).animate(curved),
            child: child,
          ),
        );
      },
    );
  }

  void _pushReader(int id) {
    Navigator.of(context).push(_readerRoute(id));
  }

  /// 划屏切到列表里的上一篇 / 下一篇
  void _openNeighbour(int currentId, int delta) {
    final items = ref.read(articlesProvider).asData?.value.items ?? const [];
    final index = items.indexWhere((a) => a.id == currentId);
    if (index < 0) return;
    final target = index + delta;
    if (target < 0 || target >= items.length) return;
    final article = items[target];
    _open(article);
    // 划屏切换：卡片堆叠里已经露出真实下一页，路由直接淡入衔接
    Navigator.of(context).pushReplacement(
      _readerRoute(article.id, from: delta, fromSwipe: true),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);

    ref.listen<int>(openLatestRequestProvider, (_, _) => _openLatestFromRequest());

    ref.listen<SyncState>(syncProvider, (prev, next) {
      final msg = next.message;
      if (msg == null || msg == prev?.message) return;
      showNotice(context, msg, duration: const Duration(seconds: 2));
    });

    // 刷新结束后如果开了「自动生成 AI 日报」，趁新文章都在的时候生成
    ref.listen<SyncState>(syncProvider, (prev, next) {
      if ((prev?.refreshing ?? false) && !next.refreshing) {
        _maybeAutoDigest();
      }
    });

    // 宽屏时自动选中第一篇文章（只预览，不擅自标已读）
    // 只订阅 firstId，别让每次文章状态变化都重建整个 HomePage
    final firstId = ref.watch(
      articlesProvider.select((s) => s.asData?.value.items.firstOrNull?.id),
    );
    final previewId = _selectedId ?? firstId;

    final body = LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final threePane = w >= 1080;
        final twoPane = w >= 760;

        if (threePane) {
          if (_drawerOpen) _scheduleCloseDrawer();
          return FScaffold(
            childPad: false,
            child: Material(
              color: p.bg,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(width: 248, child: Sidebar(onNavigate: () {})),
                  _paneDivider(p),
                  SizedBox(
                    width: 340,
                    child: ArticleList(
                      selectedId: previewId,
                      onOpen: _open,
                      compact: true,
                      onFocusRequested: () => _listFocus.requestFocus(),
                    ),
                  ),
                  _paneDivider(p),
                  Expanded(
                    child: previewId == null
                        ? const _ReaderPlaceholder()
                        : ReaderView(
                            key: ValueKey(previewId),
                            articleId: previewId,
                            markReadOnOpen: _selectedId != null,
                          ),
                  ),
                ],
              ),
            ),
          );
        }

        if (twoPane) {
          if (_drawerOpen) _scheduleCloseDrawer();
          return FScaffold(
            childPad: false,
            child: Material(
              color: p.bg,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(width: 232, child: Sidebar(onNavigate: () {})),
                  _paneDivider(p),
                  Expanded(
                    child: ArticleList(
                      selectedId: _selectedId,
                      onOpen: _openAndPush,
                      onFocusRequested: () => _listFocus.requestFocus(),
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        final theme = context.theme;
        return FScaffold(
          childPad: false,
          child: PopScope(
            canPop: !_drawerOpen,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && _drawerOpen) _closeDrawer();
            },
            child: Material(
              color: p.bg,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // 抽屉开合时内容轻微右移 + 缩小，和遮罩一起过渡，弹出更有层次
                  AnimatedBuilder(
                    animation: _drawerController,
                    child: SafeArea(
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onHorizontalDragStart: _onDrawerSwipeStart,
                        onHorizontalDragUpdate: _onDrawerSwipeUpdate,
                        onHorizontalDragEnd: _onDrawerSwipeEnd,
                        onHorizontalDragCancel: _onDrawerSwipeCancel,
                        child: ArticleList(
                          selectedId: _selectedId,
                          onMenu: _openDrawer,
                          onOpen: _openAndPush,
                          onFocusRequested: () => _listFocus.requestFocus(),
                        ),
                      ),
                    ),
                    // 始终保留同一层 Transform：拖到一半不能切换组件树结构，
                    // 否则内部 GestureDetector 会被重建、正在进行的跟手手势直接断掉。
                    builder: (context, child) {
                      final t = _drawerController.value;
                      return Transform.translate(
                        offset: Offset(28 * t, 0),
                        child: Transform.scale(
                          scale: 1 - 0.03 * t,
                          alignment: Alignment.centerLeft,
                          child: child,
                        ),
                      );
                    },
                  ),
                  // 独立的 40px 左缘拉出热区：优先于列表，但不拦截点按；
                  // 搜索框聚焦时也仍能从屏幕左缘拉出抽屉。
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    width: 40,
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onHorizontalDragStart: _onEdgeDragStart,
                      onHorizontalDragUpdate: _onEdgeDragUpdate,
                      onHorizontalDragEnd: _onEdgeDragEnd,
                      onHorizontalDragCancel: _onEdgeDragCancel,
                      child: const SizedBox.expand(),
                    ),
                  ),
                  // Forui 风格窄屏抽屉：右侧是列表，左侧从屏幕边缘滑入
                  AnimatedBuilder(
                    animation: _drawerController,
                    builder: (context, _) {
                      final drawerProgress = _drawerController.value;
                      final barrier = theme.colors.barrier;
                      return IgnorePointer(
                        ignoring: drawerProgress == 0,
                        child: Stack(
                        fit: StackFit.expand,
                        children: [
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: _closeDrawer,
                            child: ColoredBox(
                              color: barrier.withValues(
                                alpha: barrier.a * drawerProgress,
                              ),
                            ),
                          ),
                          Positioned(
                            left: 0,
                            top: 0,
                            bottom: 0,
                            width: 264,
                            child: FractionalTranslation(
                              translation: Offset(drawerProgress - 1, 0),
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onHorizontalDragStart:
                                    _onDrawerPanelSwipeStart,
                                onHorizontalDragUpdate:
                                    _onDrawerPanelSwipeUpdate,
                                onHorizontalDragEnd: _onDrawerPanelSwipeEnd,
                                onHorizontalDragCancel:
                                    _onDrawerPanelSwipeCancel,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: p.surface,
                                    border: Border(
                                      right: BorderSide(color: p.border),
                                    ),
                                    boxShadow: theme.style.shadow,
                                  ),
                                  child: SafeArea(
                                    child: Sidebar(onNavigate: _closeDrawer),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );

    // 桌面端快捷键：Ctrl/Cmd+N 加订阅，Ctrl/Cmd+R 刷新，Ctrl/Cmd+K 搜索
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
            ref.read(searchFocusRequestProvider.notifier).request(),
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true): () =>
            ref.read(searchFocusRequestProvider.notifier).request(),
        const SingleActivator(LogicalKeyboardKey.keyN, control: true): () =>
            showAddFeedDialog(context, ref),
        const SingleActivator(LogicalKeyboardKey.keyN, meta: true): () =>
            showAddFeedDialog(context, ref),
        const SingleActivator(LogicalKeyboardKey.keyR, control: true): () =>
            ref.read(syncProvider.notifier).refreshAll(),
        const SingleActivator(LogicalKeyboardKey.keyR, meta: true): () =>
            ref.read(syncProvider.notifier).refreshAll(),
      },
      child: Focus(
        focusNode: _listFocus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: body,
      ),
    );
  }

  /// 列表里的 vim 键位；返回 handled 才会吞掉事件
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    // 正在输入框里打字时一律放行
    if (_isTyping()) return KeyEventResult.ignored;

    final key = event.logicalKey;
    final shift = HardwareKeyboard.instance.isShiftPressed;

    // gg：连按两次 g
    if (key == LogicalKeyboardKey.keyG) {
      if (shift) {
        _selectEdge(last: true);
        _ggPending = false;
        return KeyEventResult.handled;
      }
      final now = DateTime.now();
      if (_ggPending && now.difference(_lastGAt) < const Duration(milliseconds: 600)) {
        _ggPending = false;
        _selectEdge(last: false);
      } else {
        _ggPending = true;
        _lastGAt = now;
      }
      return KeyEventResult.handled;
    }

    final action = vimActionFor(key,
        control: HardwareKeyboard.instance.isControlPressed,
        meta: HardwareKeyboard.instance.isMetaPressed,
        alt: HardwareKeyboard.instance.isAltPressed);
    if (action == null) return KeyEventResult.ignored;

    final items = ref.read(articlesProvider).asData?.value.items ?? const [];
    switch (action) {
      case VimAction.down:
        _moveSelection(items, 1);
      case VimAction.up:
        _moveSelection(items, -1);
      case VimAction.open:
        final id = _selectedId ?? items.firstOrNull?.id;
        if (id != null) _pushReader(id);
      case VimAction.back:
        if (_drawerOpen) _closeDrawer();
      case VimAction.refresh:
        final sel = ref.read(selectionProvider);
        ref.read(syncProvider.notifier).refreshScope(feedId: sel.feedId, folder: sel.folder);
      case VimAction.toggleRead:
        final id = _selectedId;
        if (id != null) {
          final a = ref.read(dbProvider).article(id);
          if (a != null) {
            final notifier = ref.read(articlesProvider.notifier);
            ref.read(dbProvider).markRead(id, !a.read);
            if (a.read) {
              notifier.keepUnread(id);
            } else {
              notifier.releaseKeepUnread(id);
            }
            notifier.applyRead(id, read: !a.read);
          }
        }
      case VimAction.toggleStar:
        final id = _selectedId;
        if (id != null) {
          final a = ref.read(dbProvider).article(id);
          if (a != null) {
            final next = a.copyWith(starred: !a.starred);
            ref.read(dbProvider).setStarred(id, next.starred);
            ref.read(articlesProvider.notifier).applyUpdated(next);
          }
        }
      case VimAction.search:
        ref.read(searchFocusRequestProvider.notifier).request();
      case VimAction.help:
        _showVimHelp();
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  static bool _isTyping() {
    final focus = FocusManager.instance.primaryFocus;
    final ctx = focus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText || ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  void _moveSelection(List items, int delta) {
    if (items.isEmpty) return;
    final current = items.indexWhere((a) => a.id == _selectedId);
    final next = current < 0
        ? (delta > 0 ? 0 : items.length - 1)
        : (current + delta).clamp(0, items.length - 1);
    setState(() => _selectedId = items[next].id);
  }

  void _selectEdge({required bool last}) {
    final items = ref.read(articlesProvider).asData?.value.items ?? const [];
    if (items.isEmpty) return;
    setState(() => _selectedId = last ? items.last.id : items.first.id);
  }

  void _showVimHelp() {
    showFDialog<void>(
      context: context,
      useSafeArea: true,
      builder: (context, style, animation) => FDialog(
        animation: animation,
        constraints: const BoxConstraints(minWidth: 420, maxWidth: 440),
        builder: (context, style) => Padding(
          padding: const EdgeInsets.fromLTRB(24, 22, 24, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('快捷键', style: style.titleTextStyle),
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 480),
                child: SingleChildScrollView(
                  child: Text(
                    'j / ↓       下一篇\n'
                    'k / ↑       上一篇\n'
                    'gg / G      跳到最前 / 最后\n'
                    'Enter / o   打开选中文章\n'
                    'm           标记已读/未读\n'
                    's           收藏\n'
                    'r           更新当前订阅\n'
                    '/           搜索\n'
                    '?           显示这个帮助\n'
                    '右键        更多操作（已读/收藏/复制链接…）\n'
                    '\n'
                    '阅读页里：\n'
                    'j / k       上下滚动\n'
                    'd / u       翻半页\n'
                    'gg / G      回到顶部 / 到底部\n'
                    't           翻译全文\n'
                    'n / p       下一篇 / 上一篇\n'
                    'Esc         返回列表\n'
                    'Ctrl+N      添加订阅\n'
                    'Ctrl+R      刷新全部\n'
                    'Ctrl+K      搜索',
                    style: style.bodyTextStyle.copyWith(
                      fontSize: 12.5,
                      height: 1.9,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Align(
                alignment: Alignment.centerRight,
                child: FButton(
                  size: FButtonSizeVariant.sm,
                  onPress: () => Navigator.of(context).pop(),
                  child: const Text('知道了'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

FDivider _paneDivider(AppPalette p) => FDivider(
  axis: Axis.vertical,
  style: FDividerStyle(color: p.border, padding: EdgeInsets.zero),
);

class _ReaderPlaceholder extends StatelessWidget {
  const _ReaderPlaceholder();

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return Container(
      color: p.surface,
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.menu_book_outlined, size: 30, color: p.border),
          const SizedBox(height: 12),
          Text('选一篇文章开始读', style: TextStyle(fontSize: 13, color: p.muted)),
        ],
      ),
    );
  }
}
