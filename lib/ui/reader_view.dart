import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_widget_from_html/flutter_widget_from_html.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:url_launcher/url_launcher.dart';

import '../data/code_highlight.dart';
import '../data/details_markup.dart';
import '../data/markdown.dart';
import '../data/models.dart';
import '../services/translation.dart';
import '../state/providers.dart';
import '../theme.dart';
import 'article_actions.dart';
import 'article_image.dart';
import 'article_table.dart';
import 'article_video.dart';
import 'math_view.dart';
import 'motion.dart';
import 'vim_keys.dart';
import 'web_page.dart';
import 'format.dart';
import 'notice.dart';
import 'reader_controller.dart';

class ReaderView extends ConsumerStatefulWidget {
  const ReaderView({
    super.key,
    required this.articleId,
    this.onBack,
    this.showHeader = true,
    this.markReadOnOpen = true,
    this.onPrevious,
    this.onNext,
    this.previousTitle,
    this.nextTitle,
    this.previousArticleId,
    this.nextArticleId,
    this.active = true,
    this.animateIn = true,
  });

  final int articleId;
  final VoidCallback? onBack;
  final bool showHeader;

  /// 自动预览（宽屏默认选中第一篇）时不把文章标成已读
  final bool markReadOnOpen;

  /// 手机上左右划屏切上一篇 / 下一篇；为 null 表示不支持（桌面预览）
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;

  /// 划屏时叠在下面的相邻文章卡片标题（无真实页面时的兜底预览）
  final String? previousTitle;
  final String? nextTitle;

  /// 划屏卡片堆叠时，下面预渲染的相邻文章 id
  final int? previousArticleId;
  final int? nextArticleId;

  /// false 表示只作为背景预览加载内容：不标已读、不自动摘要/翻译
  final bool active;

  /// 首次进入是否播淡入上浮动画；划屏切文章时下面已经预渲染好了，不能再淡入
  final bool animateIn;

  @override
  ConsumerState<ReaderView> createState() => _ReaderViewState();
}

class _ReaderViewState extends ConsumerState<ReaderView>
    with TickerProviderStateMixin {
  late ReaderController _c;
  final _scroll = ScrollController();

  /// 手机上滚动时收起顶栏/底部操作条，往上滑再出现（桌面不隐藏）
  bool _barsVisible = true;

  /// 滚到一定深度才浮出「回到顶部」按钮，顶部时不占地方
  bool _showTopButton = false;
  double? _scrollOffsetAtFlip;
  late final AnimationController _barsAnim = AnimationController(
    vsync: this,
    duration: Motion.normal,
    value: 1,
  );

  /// 正文到位时的轻入场：240ms 淡入 + 5px 上浮（Magpie view-in）
  late final AnimationController _enterAnim = AnimationController(
    vsync: this,
    duration: Motion.normal,
    value: 0,
  );
  /// 回到顶部按钮的淡入淡出进度（0 = 隐藏，1 = 显示）
  late final AnimationController _topBtnAnim = AnimationController(
    vsync: this,
    duration: Motion.normal,
    reverseDuration: Motion.menuOut,
    value: 0,
  );

  /// 左右划屏切文章时，页面跟手横移的偏移量（px）
  double _swipeDx = 0;
  double _swipeFrom = 0;
  double _swipeTo = 0;
  bool _swipeHorizontal = false;
  Curve _swipeCurve = Motion.slideSpring;
  VoidCallback? _pendingSwipeCb;
  Timer? _swipeResetTimer;

  /// 划屏松手回弹 / 翻页飞出动画
  late final AnimationController _swipeAnim = AnimationController(
    vsync: this,
    duration: Motion.slideDuration,
  )..addListener(() {
    if (!mounted) return;
    final t = _swipeCurve.transform(_swipeAnim.value);
    setState(() => _swipeDx = _swipeFrom + (_swipeTo - _swipeFrom) * t);
  })..addStatusListener((status) {
    if (status != AnimationStatus.completed) return;
    final cb = _pendingSwipeCb;
    _pendingSwipeCb = null;
    if (cb == null || !mounted) return;
    cb();
    // 新文章路由会盖上来；如果列表已变、回调没跳转，延迟把卡片复位
    _swipeResetTimer?.cancel();
    _swipeResetTimer = Timer(Motion.normal, () {
      if (mounted && _pendingSwipeCb == null) {
        setState(() => _swipeDx = 0);
      }
    });
  });
  static const _hideTrigger = 8.0;

  void _setBarsVisible(bool visible) {
    if (_barsVisible == visible) return;
    _barsVisible = visible;
    _barsAnim.animateTo(
      visible ? 1 : 0,
      curve: visible ? Motion.ease : Motion.iosEase,
    );
  }

  void _setShowTopButton(bool visible) {
    if (_showTopButton == visible) return;
    setState(() => _showTopButton = visible);
    _topBtnAnim.animateTo(
      visible ? 1 : 0,
      duration: visible ? Motion.normal : Motion.menuOut,
      curve: visible ? Motion.ease : Motion.iosEase,
    );
  }

  void _onScrollForBars() {
    // 回到顶部按钮：滚过一屏左右才出现
    final deep = _scroll.hasClients && _scroll.position.pixels > 600;
    if (deep != _showTopButton) {
      _setShowTopButton(deep);
    }
    if (!_narrow) return;
    if (_barsAnim.isAnimating) return;
    final pos = _scroll.position;
    // 在顶部时永远显示
    if (pos.pixels <= 0) {
      _setBarsVisible(true);
      _scrollOffsetAtFlip = null;
      return;
    }
    final offset = _scrollOffsetAtFlip;
    if (offset == null) {
      _scrollOffsetAtFlip = pos.pixels;
      return;
    }
    final delta = pos.pixels - offset;
    if (delta > _hideTrigger && _barsVisible) {
      _scrollOffsetAtFlip = pos.pixels;
      _setBarsVisible(false);
    } else if (delta < -_hideTrigger && !_barsVisible) {
      _scrollOffsetAtFlip = pos.pixels;
      _setBarsVisible(true);
    } else if (delta.abs() > _hideTrigger) {
      // 同方向继续滚：移动基准，不然要滚满两倍阈值才触发
      _scrollOffsetAtFlip = pos.pixels;
    }
  }

  bool _ggPending = false;
  DateTime _lastGAt = DateTime.fromMillisecondsSinceEpoch(0);
  final _focusNode = FocusNode(debugLabel: 'reader');

  @override
  void initState() {
    super.initState();
    if (!widget.animateIn) _enterAnim.value = 1;
    final db = ref.read(dbProvider);
    final settings = ref.read(settingsProvider);
    final article = db.article(widget.articleId);
    if (article == null) return;

    _c = ReaderController(
      db: db,
      service: ref.read(translationServiceProvider),
      article: article,
      targetLang: settings.targetLang,
      // 没翻译过就别默认停在双语/译文，先给原文
      initialMode: ReaderMode.original,
      bilingualPreferred: settings.bilingual,
      fetchPolicy: ref.read(fetchPolicyProvider),
      summarizer: ref.read(aiSummarizerProvider),
      summaryMinChars: settings.summaryMinChars,
      onArticleUpdated: (updated) => _afterFrame(() {
        ref.read(feedsProvider.notifier).reload();
        // 就地更新这一行：重查会把刚点开的文章从未读列表里抽走
        ref.read(articlesProvider.notifier).applyUpdated(updated);
      }),
    );
    // 首帧就把缓存里的译文/阅读模式/摘要恢复好，别先画原文再快速切到译文
    _c.primeCache();
    _c.addListener(_onChange);

    _scroll.addListener(_onScrollForBars);

    // 打开即已读，符合阅读器直觉。
    // 注意不能在 initState 里直接改 provider（会触发 "modify a provider while building"）
    _afterFrame(() {
      if (widget.active && widget.markReadOnOpen && !article.read) {
        _c.markRead(true);
      }
      unawaited(
        _c.load().then((_) {
          if (!mounted || !widget.active) return;
          unawaited(_c.autoSummarizeIfNeeded(auto: settings.autoSummary));
          unawaited(
            _c.autoTranslateIfNeeded(globalAuto: settings.autoTranslate),
          );
        }),
      );
      // 正文首次到位：淡入 + 5px 上浮
      if (widget.animateIn) _enterAnim.forward(from: 0);
    });
  }

  void _afterFrame(VoidCallback fn) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) fn();
    });
  }

  void _onChange() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _c.removeListener(_onChange);
    _c.dispose();
    _scroll.removeListener(_onScrollForBars);
    _scroll.dispose();
    _barsAnim.dispose();
    _enterAnim.dispose();
    _topBtnAnim.dispose();
    _swipeAnim.dispose();
    _swipeResetTimer?.cancel();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant ReaderView old) {
    super.didUpdateWidget(old);
    // 换文章：回到顶部，操作条重新亮出来
    if (widget.articleId != old.articleId) {
      _scrollOffsetAtFlip = null;
      _setBarsVisible(true);
      _setShowTopButton(false);
      _swipeAnim.stop();
      _pendingSwipeCb = null;
      _swipeHorizontal = false;
      _swipeDx = 0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final a = _c.article;
    final font = ref.watch(readingFontProvider);
    _scale = ref.watch(readerFontScaleProvider);
    final readerWidth = ref.watch(readerWidthProvider);
    final trStyle = ref.watch(
      settingsProvider.select((s) => s.translationStyle),
    );
    // 设置页换了供应商/模型/最少字数后，摘要配置跟着更新
    ref.listen(aiSummarizerProvider, (_, next) => _c.summarizer = next);
    ref.listen<TranslationSettings>(settingsProvider, (_, next) {
      _c.summaryMinChars = next.summaryMinChars;
    });

    final narrow = _narrow;
    final barsEnabled = narrow && widget.showHeader;
    // 顶栏底部加一条细线，和正文分开（窄屏滚动收起时跟着一起收）
    final toolbar = DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.border)),
      ),
      child: _toolbar(p),
    );
    final content = Container(
      color: p.surface,
      child: Column(
        children: [
          // 滚动收起：SizeTransition 真正收回布局空间，顶栏向上收、底条向下收。
          // 之前用 AnimatedSlide 只挪绘制不改布局，藏了也占着一块空白。
          if (barsEnabled)
            SizeTransition(
              sizeFactor: _barsAnim,
              alignment: Alignment.topCenter,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  toolbar,
                  if (_c.translating)
                    LinearProgressIndicator(
                      value: _c.progress.total == 0
                          ? null
                          : _c.progress.fraction,
                      minHeight: 2,
                      backgroundColor: p.surfaceAlt,
                      color: p.accent,
                    ),
                ],
              ),
            )
          else ...[
            if (widget.showHeader) toolbar,
            if (_c.translating)
              LinearProgressIndicator(
                value: _c.progress.total == 0 ? null : _c.progress.fraction,
                minHeight: 2,
                backgroundColor: p.surfaceAlt,
                color: p.accent,
              ),
          ],
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: Scrollbar(
                    controller: _scroll,
                    child: SingleChildScrollView(
                      controller: _scroll,
                      // 手机上底部操作条占了固定高度，正文尾部不需要再留一大段空白
                      padding: EdgeInsets.fromLTRB(
                        MediaQuery.sizeOf(context).width > 760 ? 40 : 20,
                        28,
                        MediaQuery.sizeOf(context).width > 760 ? 40 : 20,
                        MediaQuery.sizeOf(context).width > 760 ? 120 : 28,
                      ),
                      child: SelectionArea(
                        child: Center(
                          child: AnimatedBuilder(
                            animation: _enterAnim,
                            child: ConstrainedBox(
                              key: const ValueKey('reader-content-width-box'),
                              constraints: BoxConstraints(
                                maxWidth: readerWidth.auto
                                    ? double.infinity
                                    : readerWidth.width,
                              ),
                              child: SizedBox(
                                width: double.infinity,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    _titleBlock(p, a),
                                    if ((a.url ?? '').isNotEmpty) ...[
                                      const SizedBox(height: 9),
                                      _headerActions(a),
                                      const SizedBox(height: 14),
                                    ] else
                                      const SizedBox(height: 48),
                                    if (_c.notice != null)
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          bottom: 16,
                                        ),
                                        child: Row(
                                          children: [
                                            Icon(
                                              Icons.info_outline_rounded,
                                              size: 14,
                                              color: p.muted,
                                            ),
                                            const SizedBox(width: 6),
                                            Flexible(
                                              child: Text(
                                                _c.notice!,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  color: p.muted,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    if (_c.aiSummary != null ||
                                        _c.summarizing ||
                                        _c.summaryError != null)
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          bottom: 20,
                                        ),
                                        child: _summaryCard(p),
                                      ),
                                    if (_c.extracting && _c.blocks.isEmpty)
                                      _extractingPlaceholder(p)
                                    else if (_c.blocks.isEmpty)
                                      _emptyContent(p, a)
                                    else
                                      ..._buildBlocks(p, trStyle, font),
                                    if (_c.translateError != null)
                                      _errorNote(
                                        p,
                                        _c.translateError!,
                                        retry: false,
                                      ),
                                    if (_c.translating)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 20),
                                        child: Text(
                                          '正在翻译 ${_c.progress.done}/${_c.progress.total} 段…',
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            color: p.muted,
                                          ),
                                        ),
                                      ),
                                    _footer(p, a),
                                  ],
                                ),
                              ),
                            ),
                            builder: (context, child) {
                              final t = Motion.ease
                                  .transform(_enterAnim.value)
                                  .clamp(0.0, 1.0);
                              // 到位后直接返回原树，不长期包一层 saveLayer
                              if (t >= 1) return child!;
                              // alwaysIncludeSemantics：t=0 时不让语义树整棵消失
                              // （t=0 时 Opacity 跳过绘制，不产生 saveLayer）
                              return Opacity(
                                opacity: t,
                                alwaysIncludeSemantics: true,
                                child: Transform.translate(
                                  offset: Offset(0, 5 * (1 - t)),
                                  child: child,
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                // 滚深了才出现：右下角一个小圆按钮，不遮挡正文
                Positioned(
                  right: 20,
                  bottom: narrow ? 80 : 24,
                  child: AnimatedBuilder(
                    animation: _topBtnAnim,
                    child: _BackToTopButton(
                      onTap: () => _scrollTo(end: false),
                    ),
                    builder: (context, child) {
                      final v = _topBtnAnim.value.clamp(0.0, 1.0);
                      // 淡入基本到位才放开指针，避免不可见时能被点到
                      final interactive = _showTopButton && v >= 0.9;
                      return IgnorePointer(
                        ignoring: !interactive,
                        child: Opacity(
                          opacity: v,
                          child: Transform.translate(
                            offset: Offset(0, 8 * (1 - v)),
                            child: Transform.scale(
                              scale: 0.9 + 0.1 * v,
                              child: child,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
          if (barsEnabled)
            SizeTransition(
              sizeFactor: _barsAnim,
              alignment: Alignment.bottomCenter,
              child: _bottomBar(p),
            ),
        ],
      ),
    );

    // 划屏切文章用 Listener 自己算：不进手势竞技场，就不会跟纵向滚动、
    // 文字选择、图片上的手势抢
    final swipeable = widget.onPrevious != null || widget.onNext != null;

    // 鼠标点进阅读区就把键盘焦点交过来，之后 j/k/t 都作用于正文；
    // Listener 不参与手势竞争，不会抢走链接点击和文字选择。
    return Focus(
      focusNode: _focusNode,
      autofocus: widget.onBack != null,
      onKeyEvent: _onKey,
      child: Listener(
        onPointerDown: (e) {
          // 鼠标侧键（后退键）= 返回列表，桌面上的老习惯
          if (e.buttons == kBackMouseButton) {
            widget.onBack?.call();
            return;
          }
          if (!_focusNode.hasFocus) _focusNode.requestFocus();
          if (swipeable) _swipeDown(e);
        },
        onPointerMove: swipeable ? _swipeMove : null,
        onPointerUp: swipeable ? _swipeUp : null,
        onPointerCancel: swipeable ? (_) => _swipeReset() : null,
        child: _buildSwipeStack(p, content),
      ),
    );
  }

  /// 划屏时的卡片堆叠：当前页像卡片一样跟手滑走，下面露出相邻文章的预览卡片。
  Widget _buildSwipeStack(AppPalette p, Widget content) {
    final dx = _swipeDx;
    if (dx == 0) {
      return Transform.translate(
        key: const ValueKey('reader-swipe-layer'),
        offset: Offset.zero,
        child: content,
      );
    }
    final width = MediaQuery.sizeOf(context).width;
    final progress = (dx.abs() / width).clamp(0.0, 1.0).toDouble();
    final dir = dx < 0 ? 1 : -1;
    final neighborId = dir > 0 ? widget.nextArticleId : widget.previousArticleId;
    final radius = 18 * progress;
    final topCard = Transform.translate(
      key: const ValueKey('reader-swipe-layer'),
      offset: Offset(dx, 0),
      child: Transform.scale(
        scale: 1 - 0.04 * progress,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(
                  alpha: (p.brightness == Brightness.dark ? 0.45 : 0.16) *
                      progress,
                ),
                blurRadius: 24,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: content,
          ),
        ),
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        // 更底层的卡片边缘，给堆叠一点厚度
        Transform.scale(
          scale: 0.88 + 0.06 * progress,
          child: Container(
            margin: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: p.surfaceAlt.withValues(alpha: 0.75),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: p.border.withValues(alpha: 0.7)),
            ),
          ),
        ),
        // 下面那张相邻文章卡片：有相邻文章 id 时直接预渲染真实页面，
        // 滑开看到的就是接下来要进入的那一页，不是一张只有标题的假卡片。
        // 尺寸不做 margin 收缩（只靠 scale 视觉缩小），否则正文换行宽度
        // 和最终页面不一致，切换瞬间会看到一次宽度抖动。
        Transform.scale(
          scale: 0.94 + 0.06 * progress,
          child: Container(
            decoration: BoxDecoration(
              color: p.surface,
              borderRadius: BorderRadius.circular(18 * (1 - progress)),
              boxShadow: progress < 1
                  ? [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: (p.brightness == Brightness.dark ? 0.32 : 0.08) *
                              (1 - progress),
                        ),
                        blurRadius: 20 * (1 - progress),
                        offset: Offset(0, 6 * (1 - progress)),
                      ),
                    ]
                  : null,
            ),
            foregroundDecoration: progress < 1
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(18 * (1 - progress)),
                    border: Border.all(
                      color: p.border.withValues(alpha: 1 - progress),
                    ),
                  )
                : null,
            clipBehavior: Clip.antiAlias,
            child: neighborId != null
                ? IgnorePointer(
                    child: ExcludeSemantics(
                      child: ReaderView(
                        key: ValueKey('swipe-preview-$neighborId'),
                        articleId: neighborId,
                        active: false,
                        animateIn: false,
                        markReadOnOpen: false,
                        onBack: widget.onBack,
                        showHeader: widget.showHeader,
                        onPrevious: null,
                        onNext: null,
                      ),
                    ),
                  )
                : _SwipeTitlePreview(
                    title: dir > 0 ? widget.nextTitle : widget.previousTitle,
                    label: dir > 0 ? '下一篇' : '上一篇',
                  ),
          ),
        ),
        topCard,
      ],
    );
  }

  // -------------------------------------------------------------- 划屏切文章

  Offset? _swipeStart;
  Offset? _swipeLast;

  /// 整段手势里横向走得最远的那一下（手指最后回摆一点也还算数）
  double _swipePeak = 0;
  double _swipeVertical = 0;
  DateTime? _swipeAt;
  int _pointers = 0;

  void _swipeDown(PointerDownEvent e) {
    _pointers++;
    if (_pointers > 1) {
      // 多指（缩放之类）不算划屏
      _swipeReset();
      return;
    }
    _swipeAnim.stop();
    _swipeResetTimer?.cancel();
    _pendingSwipeCb = null;
    _swipeHorizontal = false;
    if (_swipeDx != 0) setState(() => _swipeDx = 0);
    _swipeStart = e.position;
    _swipeLast = e.position;
    _swipePeak = 0;
    _swipeVertical = 0;
    _swipeAt = DateTime.now();
  }

  void _swipeMove(PointerMoveEvent e) {
    final start = _swipeStart;
    if (start == null) return;
    _swipeLast = e.position;
    final dx = e.position.dx - start.dx;
    final dy = e.position.dy - start.dy;
    if (dx.abs() > _swipePeak) {
      _swipePeak = dx.abs();
      _lastPeakDx = dx;
    }
    if (dy.abs() > _swipeVertical) _swipeVertical = dy.abs();

    // 横向意图确定后页面跟手平移；超出可翻页方向时给橡皮筋阻力
    if (!_swipeHorizontal && dx.abs() > 8 && dx.abs() > dy.abs() * 1.1) {
      _swipeHorizontal = true;
    }
    if (_swipeHorizontal) {
      final width = MediaQuery.sizeOf(context).width;
      final allowed = dx < 0 ? widget.onNext != null : widget.onPrevious != null;
      double visual;
      if (!allowed) {
        visual = dx * 0.18;
      } else {
        final abs = dx.abs();
        final max = width * 0.55;
        final capped = abs <= max ? abs : max + (abs - max) * 0.2;
        visual = dx.sign * capped;
      }
      setState(() {
        _swipeDx = visual.clamp(-width * 0.6, width * 0.6).toDouble();
      });
    }
  }

  /// 松手没翻页：用弹簧把页面拉回原位
  void _swipeSpringBack() {
    if (_swipeHorizontal == false && _swipeDx == 0) return;
    _swipeHorizontal = false;
    if (_swipeDx == 0) return;
    _pendingSwipeCb = null;
    _swipeCurve = Motion.slideSpring;
    _swipeFrom = _swipeDx;
    _swipeTo = 0;
    _swipeAnim.duration = Motion.slideDuration;
    _swipeAnim.value = 0;
    _swipeAnim.forward();
  }

  /// 翻页：当前卡片滑出屏幕，再回调切到下一篇/上一篇
  void _swipeCommit(double dir, VoidCallback callback) {
    final width = MediaQuery.sizeOf(context).width;
    _swipeHorizontal = false;
    _pendingSwipeCb = callback;
    _swipeCurve = Motion.ease;
    _swipeFrom = _swipeDx;
    _swipeTo = dir * width * 1.08;
    _swipeAnim.duration = Motion.normal;
    _swipeAnim.value = 0;
    _swipeAnim.forward();
  }

  void _swipeUp(PointerUpEvent e) {
    _pointers = 0;
    final start = _swipeStart;
    final last = _swipeLast ?? e.position;
    final at = _swipeAt;
    _swipeStart = null;
    _swipeLast = null;
    _swipeAt = null;
    if (start == null || at == null) {
      _swipeSpringBack();
      return;
    }

    final dx = last.dx - start.dx;
    // 横向用了「最大位移」，所以手指来回抖一下也还是能翻页
    final horizontal = dx.abs() > _swipePeak ? dx.abs() : _swipePeak;
    final elapsed = DateTime.now().difference(at);

    if (horizontal < 36) {
      // 太短，多半是误触/点击
      _swipeSpringBack();
      return;
    }
    if (_swipeVertical > horizontal) {
      // 主要是竖向滚动
      _swipeSpringBack();
      return;
    }
    // 慢慢拖多半是在选字：位移不大又拖得久就不算
    if (elapsed > const Duration(milliseconds: 600) && horizontal < 90) {
      _swipeSpringBack();
      return;
    }
    if (elapsed > const Duration(milliseconds: 1200)) {
      _swipeSpringBack();
      return;
    }

    final direction = dx != 0 ? dx : (_swipePeak == 0 ? 0 : _lastPeakDx);
    if (direction == 0) {
      _swipeSpringBack();
      return;
    }
    final callback = direction < 0
        ? widget.onNext // 往左划 = 下一篇
        : widget.onPrevious; // 往右划 = 上一篇
    if (callback == null) {
      _swipeSpringBack();
      return;
    }
    final dir = direction < 0 ? -1.0 : 1.0;
    if (_swipeDx == 0) {
      // 没有视觉偏移（极快一划）：直接触发回调
      callback();
      return;
    }
    _swipeCommit(dir, callback);
  }

  /// 记录峰值时的方向（手指回摆时 end 可能回到起点附近）
  double _lastPeakDx = 0;

  void _swipeReset() {
    _pointers = 0;
    _swipeStart = null;
    _swipeLast = null;
    _swipePeak = 0;
    _swipeVertical = 0;
    _swipeAt = null;
    _swipeHorizontal = false;
    _pendingSwipeCb = null;
    _swipeResetTimer?.cancel();
    _swipeAnim.stop();
    if (_swipeDx != 0) setState(() => _swipeDx = 0);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final ctrl = HardwareKeyboard.instance.isControlPressed;
    final meta = HardwareKeyboard.instance.isMetaPressed;

    // 桌面习惯：Ctrl/Cmd+W 退出阅读、n/p 切上一篇下一篇
    if ((ctrl || meta) && key == LogicalKeyboardKey.keyW) {
      widget.onBack?.call();
      return KeyEventResult.handled;
    }
    if (!ctrl && !meta) {
      if (key == LogicalKeyboardKey.keyN && widget.onNext != null) {
        widget.onNext!.call();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyP && widget.onPrevious != null) {
        widget.onPrevious!.call();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyG) {
        if (shift) {
          _scrollTo(end: true);
        } else {
          final now = DateTime.now();
          if (_ggPending &&
              now.difference(_lastGAt) < const Duration(milliseconds: 600)) {
            _ggPending = false;
            _scrollTo(end: false);
          } else {
            _ggPending = true;
            _lastGAt = now;
          }
        }
        return KeyEventResult.handled;
      }

      switch (vimActionFor(key, control: ctrl, meta: meta)) {
        case VimAction.down:
          _scrollBy(72);
          return KeyEventResult.handled;
        case VimAction.up:
          _scrollBy(-72);
          return KeyEventResult.handled;
        case VimAction.halfDown:
          _scrollBy(MediaQuery.sizeOf(context).height * 0.5);
          return KeyEventResult.handled;
        case VimAction.halfUp:
          _scrollBy(-MediaQuery.sizeOf(context).height * 0.5);
          return KeyEventResult.handled;
        case VimAction.translate:
          if (!_c.translating) _c.translate();
          return KeyEventResult.handled;
        case VimAction.toggleRead:
          final unread = _c.article.read;
          if (unread) {
            // 手动标未读后，列表的「看过即已读」别立刻把它改回来
            ref.read(articlesProvider.notifier).keepUnread(_c.article.id);
          }
          _c.markRead(!unread);
          return KeyEventResult.handled;
        case VimAction.toggleStar:
          _c.toggleStar();
          return KeyEventResult.handled;
        case VimAction.back:
          widget.onBack?.call();
          return KeyEventResult.handled;
        default:
          return KeyEventResult.ignored;
      }
    }
    return KeyEventResult.ignored;
  }

  void _scrollBy(double dy) {
    if (!_scroll.hasClients) return;
    final target = (_scroll.offset + dy).clamp(
      0.0,
      _scroll.position.maxScrollExtent,
    );
    _scroll.animateTo(
      target,
      duration: Motion.hover,
      curve: Motion.ease,
    );
  }

  void _scrollTo({required bool end}) {
    if (!_scroll.hasClients) return;
    _scroll.animateTo(
      end ? _scroll.position.maxScrollExtent : 0,
      duration: Motion.row,
      curve: Motion.ease,
    );
  }

  // ------------------------------------------------------------- 工具栏

  /// 是否窄屏（手机）布局：顶栏精简 + 底部操作条
  bool get _narrow => MediaQuery.sizeOf(context).width < 600;

  Widget _toolbar(AppPalette p) {
    final a = _c.article;

    if (_narrow) {
      // 手机：顶栏留导航 + 来源/显示模式切换（切的是「看什么」），
      // 低频项收进「更多」；高频操作在底部操作条（见 _bottomBar）
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: SizedBox(
          height: 56,
          child: Row(
            children: [
              if (widget.onBack != null)
                PressScale(
                  scale: 0.9,
                  child: IconButton(
                    onPressed: widget.onBack,
                    icon: const Icon(Icons.arrow_back_rounded, size: 20),
                    tooltip: '返回',
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints.tightFor(
                      width: 40,
                      height: 40,
                    ),
                    padding: EdgeInsets.zero,
                  ),
                ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  a.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.2,
                    color: p.text,
                  ),
                ),
              ),
              if (_c.canSwitchSource) ...[
                _SourceSwitch(
                  source: _c.source,
                  onChanged: (src) => _c.switchSource(src),
                  compact: true,
                ),
                const SizedBox(width: 6),
              ],
              _ModeSwitch(
                mode: _c.mode,
                hasTranslation: _c.hasTranslation || _c.translating,
                onChanged: (m) => _c.setMode(m),
                compact: true,
              ),
              const SizedBox(width: 2),
              PressScale(
                scale: 0.9,
                child: PopupMenuButton<String>(
                  tooltip: '更多',
                  iconSize: 18,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  icon: Icon(
                    Icons.more_horiz_rounded,
                    size: 18,
                    color: p.muted,
                  ),
                  color: p.surface,
                  surfaceTintColor: Colors.transparent,
                  onSelected: _onMoreAction,
                  itemBuilder: (ctx) => _moreMenuItems(),
                ),
              ),
            ],
          ),
        ),
      );
    }

    // 桌面：一行放下全部（老布局）
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: SizedBox(
        height: 56,
        child: Row(
          children: [
            if (widget.onBack != null)
              PressScale(
                scale: 0.9,
                child: IconButton(
                  onPressed: widget.onBack,
                  icon: const Icon(Icons.arrow_back_rounded, size: 20),
                  tooltip: '返回',
                ),
              ),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                a.feedTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, color: p.muted),
              ),
            ),
            if (_c.canSwitchSource) ...[
              _SourceSwitch(
                source: _c.source,
                onChanged: (src) => _c.switchSource(src),
              ),
              const SizedBox(width: 8),
            ],
            _ModeSwitch(
              mode: _c.mode,
              hasTranslation: _c.hasTranslation || _c.translating,
              onChanged: (m) => _c.setMode(m),
            ),
            const SizedBox(width: 6),
            _TbButton(
              icon: _c.summarizing ? null : Icons.auto_awesome_rounded,
              busy: _c.summarizing,
              tooltip: _c.aiSummary != null ? '重新生成 AI 摘要' : 'AI 摘要',
              highlighted: _c.aiSummary != null,
              onTap: _c.summarizing
                  ? null
                  : () => _c.summarize(force: _c.aiSummary != null),
            ),
            _TbButton(
              icon: _c.translating ? null : Icons.translate_rounded,
              busy: _c.translating,
              tooltip: _c.hasTranslation ? '重新翻译' : '翻译全文',
              highlighted: _c.hasTranslation,
              onTap: _c.translating
                  ? null
                  : () => _c.translate(
                      force:
                          _c.hasTranslation && _c.mode != ReaderMode.original,
                    ),
            ),
            // 抓网页是高频操作，不放二级菜单
            _TbButton(
              icon: _c.extracting ? null : Icons.cloud_download_outlined,
              busy: _c.extracting,
              tooltip: _c.webBlocks.isEmpty ? '从网页抓取全文' : '重新抓取正文',
              onTap: (_c.extracting || a.url == null) ? null : () => _refetch(),
            ),
            _TbButton(
              icon: a.starred ? Icons.star_rounded : Icons.star_border_rounded,
              tooltip: a.starred ? '取消收藏' : '收藏',
              highlighted: a.starred,
              onTap: _c.toggleStar,
            ),
            PressScale(
              scale: 0.9,
              child: PopupMenuButton<String>(
                tooltip: '更多',
                iconSize: 20,
                padding: const EdgeInsets.all(8),
                icon: Icon(Icons.more_horiz_rounded, size: 20, color: p.muted),
                color: p.surface,
                surfaceTintColor: Colors.transparent,
                onSelected: _onMoreAction,
                itemBuilder: (ctx) => _moreMenuItems(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _onMoreAction(String v) {
    final a = _c.article;
    switch (v) {
      case 'summary':
        unawaited(_c.summarize(force: _c.aiSummary != null));
      case 'retranslate':
        ref.read(dbProvider).clearTranslations(a.id, _c.targetLang);
        _c.translate(force: true);
      case 'force_translate':
        _c.translate(force: true);
      case 'font_dec':
        ref.read(readerFontScaleProvider.notifier).decrease();
      case 'font_inc':
        ref.read(readerFontScaleProvider.notifier).increase();
      case 'webview':
        if (a.url != null) {
          openWebPage(context, url: a.url!, title: a.title);
        }
      case 'share':
        unawaited(_shareArticle(a));
      case 'clear_web':
        _c.clearWeb();
        showNotice(context, '已清掉抓取的网页，回到订阅内容');
      case 'copy_md':
        unawaited(_copyMarkdown());
      case 'open':
        if (a.url != null) _openUrl(a.url!);
    }
  }

  List<PopupMenuEntry<String>> _moreMenuItems() {
    // itemBuilder 在弹出菜单的 build 里执行，不能 ref.watch，取当前值就行
    final pct = (ref.read(readerFontScaleProvider) * 100).round();
    return [
      PopupMenuItem(
        value: 'summary',
        height: 42,
        child: Text(
          _c.aiSummary != null ? '重新生成 AI 摘要' : 'AI 摘要',
          style: const TextStyle(fontSize: 13),
        ),
      ),
      const PopupMenuItem(
        value: 'retranslate',
        height: 42,
        child: Text('清掉译文重译', style: TextStyle(fontSize: 13)),
      ),
      if (_c.webBlocks.isNotEmpty)
        const PopupMenuItem(
          value: 'clear_web',
          height: 42,
          child: Text('清掉抓取的网页', style: TextStyle(fontSize: 13)),
        ),
      const PopupMenuItem(
        value: 'force_translate',
        height: 42,
        child: Text('忽略语言判断重译', style: TextStyle(fontSize: 13)),
      ),
      PopupMenuItem(
        value: 'font_dec',
        height: 42,
        child: Text('正文字号 −（$pct%）', style: const TextStyle(fontSize: 13)),
      ),
      PopupMenuItem(
        value: 'font_inc',
        height: 42,
        child: Text('正文字号 +（$pct%）', style: const TextStyle(fontSize: 13)),
      ),
      if (embeddedWebViewSupported)
        const PopupMenuItem(
          value: 'webview',
          height: 42,
          child: Text('内嵌阅读', style: TextStyle(fontSize: 13)),
        ),
      const PopupMenuItem(
        value: 'copy_md',
        height: 42,
        child: Text('复制 Markdown', style: TextStyle(fontSize: 13)),
      ),
      const PopupMenuItem(
        value: 'share',
        height: 42,
        child: Text('分享', style: TextStyle(fontSize: 13)),
      ),
      const PopupMenuItem(
        value: 'open',
        height: 42,
        child: Text('在浏览器中打开', style: TextStyle(fontSize: 13)),
      ),
    ];
  }

  /// 手机上的底部操作条：AI 摘要 / 翻译 / 抓取 / 收藏全部靠右——
  /// 右手拿手机时拇指够得着，不占正文上方的空间。
  /// 左右留出边距：圆角屏幕上边缘内容会被屏幕圆角切掉。
  Widget _bottomBar(AppPalette p) {
    final a = _c.article;
    return Container(
      decoration: BoxDecoration(
        color: p.surface,
        border: Border(top: BorderSide(color: p.border)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 52,
          child: Row(
            children: [
              const Spacer(),
              _BottomAction(
                p: p,
                icon: _c.summarizing ? null : Icons.auto_awesome_rounded,
                busy: _c.summarizing,
                label: '摘要',
                highlighted: _c.aiSummary != null,
                onTap: _c.summarizing
                    ? null
                    : () => _c.summarize(force: _c.aiSummary != null),
              ),
              _BottomAction(
                p: p,
                icon: _c.translating ? null : Icons.translate_rounded,
                busy: _c.translating,
                label: '翻译',
                highlighted: _c.hasTranslation,
                onTap: _c.translating
                    ? null
                    : () => _c.translate(
                        force:
                            _c.hasTranslation && _c.mode != ReaderMode.original,
                      ),
              ),
              _BottomAction(
                p: p,
                icon: _c.extracting ? null : Icons.cloud_download_outlined,
                busy: _c.extracting,
                label: '抓取',
                onTap: (_c.extracting || a.url == null)
                    ? null
                    : () => _refetch(),
              ),
              _BottomAction(
                p: p,
                icon: a.starred
                    ? Icons.star_rounded
                    : Icons.star_border_rounded,
                label: '收藏',
                highlighted: a.starred,
                onTap: _c.toggleStar,
              ),
              // 右侧留出边距，别被屏幕圆角切到
              const SizedBox(width: 14),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _copyMarkdown() async {
    final title = _c.article.title.trim();
    final body = blocksToMarkdown(_c.blocks, baseUrl: _c.article.url);
    final md = title.isEmpty ? body : '# $title\n\n$body';
    if (md.trim().isEmpty) {
      showNotice(context, '这篇没有可复制的正文', error: true);
      return;
    }
    await Clipboard.setData(ClipboardData(text: md));
    if (!mounted) return;
    showNotice(context, 'Markdown 已复制', duration: const Duration(seconds: 2));
  }

  Future<void> _shareArticle(Article a) => shareArticleWithNotice(context, a);

  /// 用户主动抓取：给了反馈才不显得像没反应
  Future<void> _refetch() async {
    await _c.extract();
    if (!mounted) return;
    final err = _c.extractError;
    showNotice(context, err ?? '已抓取网页正文', error: err != null);
  }

  // ------------------------------------------------------------- 正文

  FontSpec get _font => ref.watch(readingFontProvider);

  /// 正文字号缩放，build 开头统一 watch 后写进这里
  double _scale = 1.0;
  double get _fontScale => _scale;

  Widget _summaryCard(AppPalette p) {
    final summary = _c.aiSummary;
    final error = _c.summaryError;
    final busy = _c.summarizing;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 12, 10, 14),
      decoration: BoxDecoration(
        color: p.accent.withValues(alpha: 0.055),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.accent.withValues(alpha: 0.22)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.auto_awesome_rounded, size: 16, color: p.accent),
              const SizedBox(width: 6),
              Text(
                'AI 摘要',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: p.accent,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _c.summarizer?.model ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: p.muted),
                ),
              ),
              if (!busy)
                PressScale(
                  scale: 0.96,
                  child: TextButton(
                    onPressed: () => unawaited(_c.summarize(force: true)),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 30),
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      foregroundColor: p.accent,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(
                      summary == null ? '生成' : '重新生成',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ),
            ],
          ),
          if (busy)
            Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 2),
              child: Row(
                children: [
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: p.accent,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    summary == null ? '正在生成摘要…' : '正在重新生成摘要…',
                    style: TextStyle(fontSize: 13, color: p.muted),
                  ),
                ],
              ),
            )
          else ...[
            if (summary != null)
              Padding(
                padding: const EdgeInsets.only(top: 6, bottom: 2),
                child: Text(
                  summary,
                  style: TextStyle(fontSize: 14.5, height: 1.75, color: p.text),
                ),
              ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  error,
                  style: TextStyle(fontSize: 13, height: 1.5, color: p.accent),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _titleBlock(AppPalette p, Article a) {
    final font = _font;
    final style = ref.watch(settingsProvider.select((s) => s.translationStyle));
    final titleTranslation = _c.mode == ReaderMode.original
        ? null
        : _c.translations[-1];
    final showOriginalTitle =
        _c.mode != ReaderMode.translated || titleTranslation == null;

    final meta = <Widget>[
      Text(a.feedTitle, style: TextStyle(fontSize: 12.5, color: p.muted)),
      if (a.author != null && a.author!.trim().isNotEmpty) ...[
        _dot(p),
        Text(
          a.author!.trim(),
          style: TextStyle(fontSize: 12.5, color: p.muted),
        ),
      ],
      _dot(p),
      Text(
        dateLine(a.published),
        style: TextStyle(fontSize: 12.5, color: p.muted),
      ),
      if (a.wordCount > 0) ...[
        _dot(p),
        Text(
          '${a.wordCount} 字',
          style: TextStyle(fontSize: 12.5, color: p.muted),
        ),
      ],
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showOriginalTitle)
          Text(
            a.title,
            style: TextStyle(
              fontSize: 32,
              height: 1.36,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.7,
              color: p.text,
              fontFamily: font.family,
              fontFamilyFallback: font.fallback,
            ),
          ),
        if (titleTranslation != null && _c.mode != ReaderMode.original) ...[
          if (showOriginalTitle) const SizedBox(height: 10),
          Builder(
            builder: (_) {
              final text = Text(
                titleTranslation,
                style: TextStyle(
                  fontSize: showOriginalTitle ? 20 : 32,
                  height: 1.45,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.3,
                  color: showOriginalTitle ? p.muted : p.text,
                  fontFamily: font.family,
                  fontFamilyFallback: font.fallback,
                ),
              );
              // 仅译文时标题就是标题，不套引文框；双语时按设置样式区分
              if (!showOriginalTitle) return text;
              return switch (style) {
                'plain' => text,
                'card' => Container(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                  decoration: BoxDecoration(
                    color: p.surfaceAlt.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: text,
                ),
                _ => Container(
                  padding: const EdgeInsets.fromLTRB(12, 0, 0, 0),
                  decoration: BoxDecoration(
                    border: Border(
                      left: BorderSide(
                        color: p.accent.withValues(alpha: 0.35),
                        width: 2,
                      ),
                    ),
                  ),
                  child: text,
                ),
              };
            },
          ),
        ],
        const SizedBox(height: 18),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 0,
          runSpacing: 4,
          children: meta,
        ),
      ],
    );
  }

  /// 标题下的操作行：「内嵌阅读 / 在浏览器打开」。
  Widget _headerActions(Article a) {
    // 左移 8 把按钮的横向 padding 抵掉：图标边缘对齐标题/正文左边
    return Transform.translate(
      offset: const Offset(-8, 0),
      child: Wrap(
        spacing: 0,
        runSpacing: 2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (embeddedWebViewSupported)
            PressScale(
              scale: 0.96,
              child: TextButton.icon(
                onPressed: () => openWebPage(
                  context,
                  url: a.url!,
                  title: a.title,
                ),
                style: _headerActionStyle,
                icon: const Icon(Icons.auto_stories_outlined, size: 15),
                label: const Text('内嵌阅读', style: TextStyle(fontSize: 12.5)),
              ),
            ),
          PressScale(
            scale: 0.96,
            child: TextButton.icon(
              onPressed: () => _openUrl(a.url!),
              style: _headerActionStyle,
              icon: const Icon(Icons.open_in_new_rounded, size: 15),
              label: const Text('在浏览器打开', style: TextStyle(fontSize: 12.5)),
            ),
          ),
        ],
      ),
    );
  }

  /// 标题下的链接按钮：保留 TextButton 的按下反馈，但把内边距压扁，
  /// 免得按钮盒子的上下留白把 meta 与正文之间的间距拉得不均匀。
  static final ButtonStyle _headerActionStyle = TextButton.styleFrom(
    // 竖向内边距留够：手机上手指点得中，紧凑感靠上下间距控制
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
    minimumSize: Size.zero,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );

  Widget _dot(AppPalette p) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 7),
    child: Text(
      '·',
      style: TextStyle(fontSize: 12.5, color: p.muted.withValues(alpha: 0.6)),
    ),
  );

  /// 代码块：按语言做轻量高亮（见 code_highlight.dart），配色跟着亮/暗主题走。
  TextSpan _codeSpan(AppPalette p, Block b) {
    final tokens = highlightCode(b.text, codeLanguageOf(b.html));
    final dark = p.brightness == Brightness.dark;
    Color colorOf(CodeTokenKind kind) => switch (kind) {
      CodeTokenKind.plain => p.text,
      CodeTokenKind.keyword =>
        dark ? const Color(0xFFD59BE8) : const Color(0xFF8A3D9E),
      CodeTokenKind.type =>
        dark ? const Color(0xFF8CC4DE) : const Color(0xFF2F6B9A),
      CodeTokenKind.function =>
        dark ? const Color(0xFFE5C07B) : const Color(0xFF8A621C),
      CodeTokenKind.string =>
        dark ? const Color(0xFF9ACB8A) : const Color(0xFF3F7F4A),
      CodeTokenKind.number => p.accent,
      CodeTokenKind.comment => p.muted,
      CodeTokenKind.meta =>
        dark ? const Color(0xFFCBA6F7) : const Color(0xFF7A3FA0),
    };
    return TextSpan(
      children: [
        for (final t in tokens)
          TextSpan(
            text: t.text,
            style: t.kind == CodeTokenKind.plain
                ? null
                : TextStyle(color: colorOf(t.kind)),
          ),
      ],
    );
  }

  /// 每块渲染结果的缓存：翻译逐段回来时只重建那一块，
  /// 其余块直接复用同一个 Widget 实例（框架会跳过整棵子树的 rebuild，
  /// HTML 解析、代码高亮、表格解析都不用重跑）。
  final _blockCache = <String, Widget>{};

  List<Widget> _buildBlocks(AppPalette p, String style, FontSpec font) {
    final out = <Widget>[];
    final next = <String, Widget>{};
    final mode = _c.mode.index;
    final palette = p.brightness.index;
    final fontKey = '${font.family}|${font.fallback.join(',')}';
    final referer = _referer ?? '';
    for (var i = 0; i < _c.blocks.length; i++) {
      final b = _c.blocks[i];
      final tr = _c.translations[i];
      final key =
          '$i|$mode|$palette|$fontKey|$style|$_bodySize|${b.kind.index}|'
          '${b.html.hashCode}|${b.html.length}|${b.text.hashCode}|'
          '${tr?.hashCode}|$referer|${_c.article.id}';
      final widget = _blockCache[key] ?? _block(p, b, tr);
      next[key] = widget;
      out.add(widget);
    }
    _blockCache
      ..clear()
      ..addAll(next);
    return out;
  }

  Widget _block(AppPalette p, Block b, String? tr) {
    final showOriginal = _c.mode != ReaderMode.translated || tr == null;
    final showTranslation = tr != null && _c.mode != ReaderMode.original;

    final original = showOriginal
        ? _originalBlock(p, b)
        : const SizedBox.shrink();
    final translation = showTranslation ? _translationBlock(p, tr, b) : null;

    if (_c.mode == ReaderMode.bilingual && showTranslation && showOriginal) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [original, const SizedBox(height: 6), translation!],
        ),
      );
    }
    return translation ?? original;
  }

  /// 正文排版统一在这里控制节奏：块间距固定，块内部一律清零外边距，
  /// 否则 HtmlWidget 自带的 p 默认 margin 会和外面的 padding 叠加，
  /// 段距忽大忽小，就是「抓来的网页看着糙」的主因。
  ///
  /// 行高 1.65、段距 19（约 1.15 字高）：中文行距太松时整段会糊成一片，
  /// 段与段之间又贴得太近，读起来就没有停顿感。
  /// 字号在参考市面阅读 App（微信读书 / Medium）的区间里取：桌面 17.5、
  /// 窄屏收到 16.8，免得手机上每行没几个字、翻屏太勤；字距归零，中文默认紧排。
  static const _bodySizeWide = 17.5;
  static const _bodySizeNarrow = 16.8;
  static const _bodyHeight = 1.65;
  static const _blockGap = 19.0;
  static const _listGap = 10.0;
  static const _headingGapTop = 28.0;
  static const _headingGapBottom = 10.0;

  double get _bodySize =>
      (_narrow ? _bodySizeNarrow : _bodySizeWide) * _fontScale;

  Widget _originalBlock(AppPalette p, Block b) {
    switch (b.kind) {
      case BlockKind.divider:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 26),
          child: Center(
            child: Container(width: 44, height: 1, color: p.border),
          ),
        );

      case BlockKind.image:
        final src = _imgSrc(b.html);
        if (src == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: _image(p, src),
        );

      case BlockKind.video:
        return ArticleVideo(
          html: b.html,
          referer: _referer,
          onOpen: _openMedia,
        );

      case BlockKind.code:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Container(
            width: double.infinity,
            decoration: BoxDecoration(
              color: p.surfaceAlt,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: p.border.withValues(alpha: 0.7)),
            ),
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Text.rich(
                _codeSpan(p, b),
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontFamilyFallback: const [
                    'JetBrains Mono',
                    'Cascadia Code',
                    'Menlo',
                  ],
                  fontSize: 13 * _fontScale,
                  height: 1.7,
                  color: p.text,
                ),
              ),
            ),
          ),
        );

      case BlockKind.quote:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
            decoration: BoxDecoration(
              color: p.surfaceAlt.withValues(alpha: 0.55),
              borderRadius: const BorderRadius.only(
                topRight: Radius.circular(8),
                bottomRight: Radius.circular(8),
              ),
              border: Border(
                left: BorderSide(
                  color: p.accent.withValues(alpha: 0.5),
                  width: 3,
                ),
              ),
            ),
            // 引用块保持端正：斜体在中文里既难认又没这个排版习惯
            child: _html(b.html, p, muted: true),
          ),
        );

      case BlockKind.list:
        return Padding(
          padding: const EdgeInsets.only(bottom: _listGap),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 22,
                child: Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    _markerOf(b.html),
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 15 * _fontScale,
                      height: _bodyHeight,
                      color: p.muted,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              // 标记已经由左边的 _markerOf 画了，正文 HTML 里那份得摘掉，
              // 不然列表项前面会并排出现两个圆点 / 序号
              Expanded(child: _html(_withoutMarker(b.html), p)),
            ],
          ),
        );

      case BlockKind.heading:
        return Padding(
          padding: const EdgeInsets.only(
            top: _headingGapTop,
            bottom: _headingGapBottom,
          ),
          child: _html(b.html, p, heading: true),
        );

      case BlockKind.table:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 14),
          child: ArticleTable(
            html: b.html,
            bodyStyle: TextStyle(
              fontSize: _bodySize,
              height: _bodyHeight,
              color: p.text,
              fontFamily: _font.family,
              fontFamilyFallback: _font.fallback,
            ),
            onTapUrl: (url) => _openUrl(url),
            imageBuilder: (src) => _image(p, src, inline: true),
          ),
        );

      case BlockKind.paragraph:
        return Padding(
          padding: const EdgeInsets.only(bottom: _blockGap),
          child: _html(b.html, p),
        );

      case BlockKind.details:
        return Padding(
          padding: const EdgeInsets.only(bottom: _blockGap),
          child: _html(b.html, p),
        );
    }
  }

  /// 译文里夹的图/视频/内嵌框架补回原位（只显示译文时原文 DOM 不在）。
  Widget _withTranslatedMedia(AppPalette p, Block? block, Widget body) {
    if (block == null) return body;
    final media = _mediaOf(p, block.html);
    if (media.isEmpty) return body;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final m in media)
          if (!m.afterText) m.widget,
        body,
        for (final m in media)
          if (m.afterText) m.widget,
      ],
    );
  }

  /// 仅译文：按原块类型（标题/列表/引用/正文）排版，别把整篇压成一种格式。
  Widget _translatedOriginalBlock(
    AppPalette p,
    Block? block,
    String text,
    TextStyle base,
  ) {
    final kind = block?.kind ?? BlockKind.paragraph;
    switch (kind) {
      case BlockKind.heading:
        return Padding(
          padding: const EdgeInsets.only(
            top: _headingGapTop,
            bottom: _headingGapBottom,
          ),
          child: _withTranslatedMedia(
            p,
            block,
            buildMathText(
              text,
              style: base.copyWith(
                fontSize: 19.5 * _fontScale,
                height: 1.45,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        );
      case BlockKind.list:
        final marker = _markerOf(block?.html ?? '');
        return Padding(
          padding: const EdgeInsets.only(bottom: _listGap),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 22,
                child: Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    marker,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 15 * _fontScale,
                      height: _bodyHeight,
                      color: p.muted,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _withTranslatedMedia(
                  p,
                  block,
                  buildMathText(text, style: base),
                ),
              ),
            ],
          ),
        );
      case BlockKind.quote:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
            decoration: BoxDecoration(
              color: p.surfaceAlt.withValues(alpha: 0.55),
              borderRadius: const BorderRadius.only(
                topRight: Radius.circular(8),
                bottomRight: Radius.circular(8),
              ),
              border: Border(
                left: BorderSide(
                  color: p.accent.withValues(alpha: 0.5),
                  width: 3,
                ),
              ),
            ),
            child: _withTranslatedMedia(
              p,
              block,
              buildMathText(
                text,
                style: base.copyWith(color: p.text.withValues(alpha: 0.88)),
              ),
            ),
          ),
        );
      case BlockKind.paragraph:
        return Padding(
          padding: const EdgeInsets.only(bottom: _blockGap),
          child: _withTranslatedMedia(
            p,
            block,
            buildMathText(text, style: base),
          ),
        );
      case BlockKind.divider:
      case BlockKind.image:
      case BlockKind.video:
      case BlockKind.code:
      case BlockKind.table:
      case BlockKind.details:
        return Padding(
          padding: const EdgeInsets.only(bottom: _blockGap),
          child: _withTranslatedMedia(
            p,
            block,
            buildMathText(text, style: base),
          ),
        );
    }
  }

  Widget _translationBlock(AppPalette p, String text, [Block? block]) {
    final bilingual = _c.mode == ReaderMode.bilingual;
    final style = ref.watch(settingsProvider.select((s) => s.translationStyle));
    final base = TextStyle(
      fontSize: bilingual ? 16.5 * _fontScale : _bodySize,
      height: _bodyHeight,
      color: p.text,
      fontFamily: _font.family,
      fontFamilyFallback: _font.fallback,
    );

    final kind = block?.kind ?? BlockKind.paragraph;

    // 可折叠块（details/summary）：只换里面的文字，标签结构保持原样
    if (kind == BlockKind.details && block != null) {
      final html = restoreDetailsHtml(block.html, text);
      final body = _html(html, p);
      if (!bilingual) {
        return Padding(
          padding: const EdgeInsets.only(bottom: _blockGap),
          child: body,
        );
      }
      return switch (style) {
        'plain' => Padding(
          padding: const EdgeInsets.only(bottom: _blockGap),
          child: body,
        ),
        'card' => Container(
          margin: const EdgeInsets.only(bottom: _blockGap),
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          decoration: BoxDecoration(
            color: p.surfaceAlt.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(8),
          ),
          child: body,
        ),
        _ => Container(
          margin: const EdgeInsets.only(bottom: _blockGap),
          padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
          decoration: BoxDecoration(
            color: p.surfaceAlt.withValues(alpha: 0.5),
            borderRadius: const BorderRadius.only(
              topRight: Radius.circular(6),
              bottomRight: Radius.circular(6),
            ),
            border: Border(
              left: BorderSide(
                color: p.accent.withValues(alpha: 0.4),
                width: 2,
              ),
            ),
          ),
          child: body,
        ),
      };
    }

    // 只显示译文：直接按原块结构渲染，标题还是标题、列表还是列表
    if (!bilingual) {
      return _translatedOriginalBlock(p, block, text, base);
    }

    // 双语：原文已经保留原结构，译文块再按「译文样式」设置呈现
    if (kind == BlockKind.quote) {
      // 引用块的译文继续用引用块样式（这是原文结构的一部分）
      return Padding(
        padding: const EdgeInsets.only(bottom: _blockGap),
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
          decoration: BoxDecoration(
            color: p.surfaceAlt.withValues(alpha: 0.55),
            borderRadius: const BorderRadius.only(
              topRight: Radius.circular(8),
              bottomRight: Radius.circular(8),
            ),
            border: Border(
              left: BorderSide(
                color: p.accent.withValues(alpha: 0.5),
                width: 3,
              ),
            ),
          ),
          child: buildMathText(
            text,
            style: base.copyWith(color: p.text.withValues(alpha: 0.88)),
          ),
        ),
      );
    }

    final Widget body;
    if (kind == BlockKind.list) {
      final marker = _markerOf(block?.html ?? '');
      body = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 22,
            child: Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                marker,
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 15 * _fontScale,
                  height: _bodyHeight,
                  color: p.muted,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(child: buildMathText(text, style: base)),
        ],
      );
    } else if (kind == BlockKind.heading) {
      body = buildMathText(
        text,
        style: base.copyWith(fontWeight: FontWeight.w600),
      );
    } else {
      body = buildMathText(text, style: base);
    }

    return switch (style) {
      'plain' => Padding(
        padding: const EdgeInsets.only(bottom: _blockGap),
        child: body,
      ),
      'card' => Container(
        margin: const EdgeInsets.only(bottom: _blockGap),
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        decoration: BoxDecoration(
          color: p.surfaceAlt.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(8),
        ),
        child: body,
      ),
      _ => Container(
        margin: const EdgeInsets.only(bottom: _blockGap),
        padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
        decoration: BoxDecoration(
          color: p.surfaceAlt.withValues(alpha: 0.5),
          borderRadius: const BorderRadius.only(
            topRight: Radius.circular(6),
            bottomRight: Radius.circular(6),
          ),
          border: Border(
            left: BorderSide(color: p.accent.withValues(alpha: 0.4), width: 2),
          ),
        ),
        child: body,
      ),
    };
  }

  Widget _html(
    String html,
    AppPalette p, {
    bool heading = false,
    bool muted = false,
  }) {
    final style = TextStyle(
      fontSize: heading ? 19.5 * _fontScale : _bodySize,
      height: heading ? 1.45 : _bodyHeight,
      color: muted ? p.text.withValues(alpha: 0.88) : p.text,
      fontWeight: heading ? FontWeight.w600 : FontWeight.w400,
      fontFamily: _font.family,
      fontFamilyFallback: _font.fallback,
    );
    return HtmlWidget(
      html,
      key: ValueKey(html.hashCode ^ _c.mode.index),
      textStyle: style,
      // 关键：把 HTML 元素自带的 margin/padding 全部压平，
      // 节奏完全由上面的「块」来控制
      customStylesBuilder: (el) => switch (el.localName) {
        'p' || 'div' || 'span' || 'section' => {'margin': '0', 'padding': '0'},
        'h1' => {
          'margin': '0',
          'font-size': '1.22em',
          'font-weight': '700',
          'line-height': '1.35',
        },
        'h2' => {
          'margin': '0',
          'font-size': '1.14em',
          'font-weight': '600',
          'line-height': '1.4',
        },
        'h3' => {
          'margin': '0',
          'font-size': '1.02em',
          'font-weight': '600',
          'line-height': '1.45',
        },
        'h4' ||
        'h5' ||
        'h6' => {'margin': '0', 'font-size': '0.98em', 'font-weight': '600'},
        'ul' => {'margin': '0', 'padding-left': '1.2em'},
        'ol' => {'margin': '0', 'padding-left': '1.4em'},
        'li' => {'margin': '0 0 0.35em 0'},
        'blockquote' => {'margin': '0', 'padding': '0'},
        'figure' => {'margin': '0'},
        'details' => {'margin': '0'},
        'summary' => {'font-weight': '600'},
        'figcaption' => {
          'margin': '0',
          'font-size': '0.8em',
          'color': _hex(p.muted),
          'text-align': 'center',
        },
        'a' => {'color': _hex(p.link), 'text-decoration': 'none'},
        'code' => {
          'background-color': _hex(p.surfaceAlt),
          'padding': '0.12em 0.32em',
          'font-size': '0.9em',
        },
        'pre' => {'margin': '0', 'padding': '0'},
        'img' => {'max-width': '100%'},
        // 表格：原文多半没带样式，读起来像一堆错位的字。这里统一给网格线、
        // 表头底色，并把字号收小一点，免得一张表占满整屏。
        'table' => {
          'margin': '0',
          'border-collapse': 'collapse',
          'font-size': '0.88em',
        },
        'th' => {
          'padding': '7px 10px',
          'border': '1px solid ${_hex(p.border)}',
          'background-color': _hex(p.surfaceAlt),
          'font-weight': '600',
          'text-align': 'left',
          'line-height': '1.5',
        },
        'td' => {
          'padding': '7px 10px',
          'border': '1px solid ${_hex(p.border)}',
          'text-align': 'left',
          'vertical-align': 'top',
          'line-height': '1.55',
        },
        'caption' => {
          'margin': '0 0 4px 0',
          'font-size': '0.9em',
          'color': _hex(p.muted),
          'text-align': 'left',
        },
        _ => null,
      },
      customWidgetBuilder: (el) {
        final math = buildHtmlMathWidget(el, style: style);
        if (math != null) return math;
        if (el.localName != 'img') return null;
        final src = el.attributes['src'];
        if (src == null || src.isEmpty) return null;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: _image(p, src, inline: true),
        );
      },
      onTapUrl: (url) {
        _openUrl(url);
        return true;
      },
    );
  }

  Widget _extractingPlaceholder(AppPalette p) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Row(
        children: [
          SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 1.6, color: p.muted),
          ),
          const SizedBox(width: 12),
          Text('正在抓取正文…', style: TextStyle(fontSize: 13, color: p.muted)),
        ],
      ),
    );
  }

  Widget _emptyContent(AppPalette p, Article a) {
    final summary = stripHtml(a.summaryHtml);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          summary.isEmpty ? '这篇没有正文内容。' : summary,
          style: TextStyle(fontSize: 17, height: 1.8, color: p.text),
        ),
      ],
    );
  }

  Widget _errorNote(AppPalette p, String msg, {required bool retry}) {
    return Container(
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: p.accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(Icons.info_outline_rounded, size: 15, color: p.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(msg, style: TextStyle(fontSize: 12.5, color: p.accent)),
          ),
          if (retry)
            TextButton(
              onPressed: _c.extracting ? null : () => _c.extract(),
              child: const Text('重试', style: TextStyle(fontSize: 12.5)),
            ),
        ],
      ),
    );
  }

  Widget _footer(AppPalette p, Article a) {
    return Padding(
      padding: const EdgeInsets.only(top: 40),
      child: _c.extractError != null
          ? Text(
              _c.extractError!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                color: p.muted.withValues(alpha: 0.8),
              ),
            )
          : (_c.webBlocks.isNotEmpty
                ? Text(
                    '网页正文已缓存',
                    style: TextStyle(
                      fontSize: 11,
                      color: p.muted.withValues(alpha: 0.7),
                    ),
                  )
                : const SizedBox.shrink()),
    );
  }

  String? get _referer => _c.article.url;

  Widget _image(AppPalette p, String src, {bool inline = false}) =>
      ArticleImage(url: src, referer: _referer, inline: inline);

  /// 从一段正文 HTML 里按原顺序拽出「不是文字」的东西：图片、视频、内嵌框架，
  /// 顺便记下它出现在文字之前还是之后，好在译文里摆回原来的位置。
  List<_Media> _mediaOf(AppPalette p, String html) {
    final out = <_Media>[];
    if (!RegExp(
      r'<(img|video|iframe)\b',
      caseSensitive: false,
    ).hasMatch(html)) {
      return out;
    }

    dom.DocumentFragment frag;
    try {
      frag = html_parser.parseFragment(html);
    } catch (_) {
      return out;
    }

    var seenText = false;
    void visit(dom.Node node) {
      if (node is dom.Text) {
        if (node.text.trim().isNotEmpty) seenText = true;
        return;
      }
      if (node is! dom.Element) return;
      final tag = node.localName;
      if (tag == 'img' || tag == 'video' || tag == 'iframe') {
        final widget = _mediaWidget(p, node);
        if (widget != null) out.add(_Media(widget, afterText: seenText));
        return;
      }
      for (final child in node.nodes.toList()) {
        visit(child);
      }
    }

    for (final node in frag.nodes.toList()) {
      visit(node);
    }
    return out;
  }

  Widget? _mediaWidget(AppPalette p, dom.Element el) {
    if (el.localName == 'img') {
      final src = el.attributes['src'];
      if (src == null || src.isEmpty) return null;
      // 用行内模式：大图照样铺满栏宽，小图标（公式、emoji 之类）不会被拉大
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: _image(p, src, inline: true),
      );
    }
    // 视频 / 内嵌框架：原生阅读页没有视频播放器，给可点击的预览卡片
    if (el.localName == 'video' ||
        el.localName == 'audio' ||
        el.localName == 'iframe') {
      return ArticleVideo(
        html: el.outerHtml,
        referer: _referer,
        onOpen: _openMedia,
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: _html(el.outerHtml, p),
    );
  }

  void _openMedia(String url, {required bool embedded}) {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    // 统一优先用内嵌浏览器打开：返回即可停止播放，不会把音频留在外部播放器后台响
    if (embeddedWebViewSupported &&
        (uri.scheme == 'http' || uri.scheme == 'https')) {
      unawaited(openWebPage(context, url: url));
      return;
    }
    unawaited(launchUrl(uri, mode: LaunchMode.externalApplication));
  }

  static String _markerOf(String html) {
    final m = RegExp(r'<span class="mk">(.*?)</span>').firstMatch(html);
    return m?.group(1) ?? '•';
  }

  /// 去掉数据层塞进列表项 HTML 的标记（标记由左侧单独绘制）
  static String _withoutMarker(String html) =>
      html.replaceFirst(RegExp(r'<span class="mk">.*?</span>'), '');

  static String? _imgSrc(String html) =>
      RegExp(r'src="([^"]+)"').firstMatch(html)?.group(1);

  static String _hex(Color c) =>
      '#${c.toARGB32().toRadixString(16).padLeft(8, '0').substring(2)}';

  static Future<void> _openUrl(String url) => openInExternalBrowser(url);
}

/// 阅读页右下角的「回到顶部」小按钮：和纸面同色，细边 + 轻投影
class _BackToTopButton extends StatelessWidget {
  const _BackToTopButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return Tooltip(
      message: '回到顶部',
      waitDuration: const Duration(milliseconds: 400),
      child: PressScale(
        scale: 0.9,
        child: Material(
          color: p.surface,
          elevation: 2,
          shadowColor: Colors.black.withValues(alpha: 0.2),
          shape: CircleBorder(side: BorderSide(color: p.border)),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: 38,
              height: 38,
              child: Icon(
                Icons.vertical_align_top_rounded,
                size: 18,
                color: p.muted,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 可按压反馈：只有能点的才给缩放，禁用态不跟着动
Widget _pressable(VoidCallback? onTap, Widget child, {double scale = 0.9}) =>
    onTap == null ? child : PressScale(scale: scale, child: child);

/// 译文里要补回去的一个媒体块；[afterText] 表示它在原文里排在文字后面。
class _Media {
  const _Media(this.widget, {required this.afterText});
  final Widget widget;
  final bool afterText;
}

// ------------------------------------------------------------------ 小组件

/// 没有相邻文章 id 时的兜底预览（只显示标题的卡片）。
class _SwipeTitlePreview extends StatelessWidget {
  const _SwipeTitlePreview({required this.title, required this.label});

  final String? title;
  final String label;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 28, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                letterSpacing: 0.6,
                fontWeight: FontWeight.w600,
                color: p.muted,
              ),
            ),
            const SizedBox(height: 8),
            if (title != null && title!.isNotEmpty)
              Text(
                title!,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 20,
                  height: 1.32,
                  fontWeight: FontWeight.w600,
                  color: p.text.withValues(alpha: 0.86),
                ),
              ),
            const Spacer(),
          ],
        ),
      ),
    );
  }
}

class _ModeSwitch extends StatelessWidget {
  const _ModeSwitch({
    required this.mode,
    required this.hasTranslation,
    required this.onChanged,
    this.compact = false,
  });

  final ReaderMode mode;
  final bool hasTranslation;
  final ValueChanged<ReaderMode> onChanged;

  /// 窄屏上挤一挤：字小一点、内边距窄一点
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    Widget item(String label, ReaderMode m, {bool enabled = true}) {
      final active = mode == m;
      final chip = Padding(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 6 : 9,
          vertical: 4,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: compact ? 11.5 : 12,
            color: enabled
                ? (active ? p.text : p.muted)
                : p.muted.withValues(alpha: 0.4),
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      );
      return GestureDetector(
        onTap: enabled ? () => onChanged(m) : null,
        child: enabled ? PressScale(scale: 0.96, child: chip) : chip,
      );
    }

    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: p.surfaceAlt,
        borderRadius: BorderRadius.circular(8),
      ),
      child: _SlidingPill(
        selectedIndex: switch (mode) {
          ReaderMode.original => 0,
          ReaderMode.translated => 1,
          ReaderMode.bilingual => 2,
        },
        radius: 6,
        children: [
          item('原文', ReaderMode.original),
          item('译文', ReaderMode.translated, enabled: hasTranslation),
          item('双语', ReaderMode.bilingual, enabled: hasTranslation),
        ],
      ),
    );
  }
}

/// 分段控件里滑动的选中 pill：切换选中项时用弹簧滑到新位置。
/// 首次直接落位、布局变化直接贴位、连点从当前位置续滑。
class _SlidingPill extends StatefulWidget {
  const _SlidingPill({
    required this.selectedIndex,
    required this.children,
    required this.radius,
  });

  final int selectedIndex;
  final List<Widget> children;
  final double radius;

  @override
  State<_SlidingPill> createState() => _SlidingPillState();
}

class _SlidingPillState extends State<_SlidingPill>
    with SingleTickerProviderStateMixin {
  final _stackKey = GlobalKey();
  final _keys = <GlobalKey>[];
  late final AnimationController _ctrl;
  Rect? _from;
  Rect? _to;
  bool _visible = false;
  bool _animating = false;
  int? _pendingFrom;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: Motion.slideDuration)
      ..addStatusListener((status) {
        if (status != AnimationStatus.completed) return;
        _animating = false;
      });
  }

  @override
  void didUpdateWidget(covariant _SlidingPill old) {
    super.didUpdateWidget(old);
    if (old.selectedIndex != widget.selectedIndex) {
      _pendingFrom = old.selectedIndex;
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  GlobalKey _keyAt(int i) {
    while (_keys.length <= i) {
      _keys.add(GlobalKey());
    }
    return _keys[i];
  }

  Rect? _rectFor(int i) {
    if (i < 0 || i >= _keys.length) return null;
    final stackBox = _stackKey.currentContext?.findRenderObject() as RenderBox?;
    final box = _keys[i].currentContext?.findRenderObject() as RenderBox?;
    if (stackBox == null || !stackBox.attached) return null;
    if (box == null || !box.attached) return null;
    final topLeft = box.localToGlobal(Offset.zero, ancestor: stackBox);
    return topLeft & box.size;
  }

  void _sync() {
    if (!mounted) return;
    final oldSelected = _pendingFrom;
    _pendingFrom = null;
    final next = _rectFor(widget.selectedIndex);
    if (next == null) return;
    if (!_visible) {
      _from = next;
      _to = next;
      _visible = true;
      _animating = false;
      _ctrl.value = 1;
      setState(() {});
      return;
    }
    if (oldSelected != null && oldSelected != widget.selectedIndex) {
      final current = (_animating && _from != null && _to != null)
          ? Rect.lerp(_from, _to, Motion.slideSpring.transform(_ctrl.value))!
          : (_to ?? next);
      _from = current;
      _to = next;
      _animating = true;
      _ctrl.forward(from: 0);
      setState(() {});
    } else if (_to != next) {
      // 布局变化（窗口缩放、禁用态变化）：直接贴到新位置
      _from = next;
      _to = next;
      _animating = false;
      _ctrl.value = 1;
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
    final shadowColor = Color(0xFF000000).withValues(
      alpha: p.brightness == Brightness.dark ? 0.28 : 0.06,
    );
    final from = _from;
    final to = _to;
    return Stack(
      key: _stackKey,
      clipBehavior: Clip.none,
      children: [
        if (_visible && from != null && to != null)
          AnimatedBuilder(
            animation: _ctrl,
            builder: (context, _) {
              final t = Motion.slideSpring.transform(_ctrl.value);
              final rect = Rect.lerp(from, to, t)!;
              return Positioned(
                left: rect.left,
                top: rect.top,
                width: rect.width,
                height: rect.height,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: p.surface,
                      borderRadius: BorderRadius.circular(widget.radius),
                      border: Border.all(
                        color: p.border.withValues(alpha: 0.85),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: shadowColor,
                          blurRadius: 2,
                          offset: const Offset(0, 1),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < widget.children.length; i++)
              KeyedSubtree(key: _keyAt(i), child: widget.children[i]),
          ],
        ),
      ],
    );
  }
}

class _TbButton extends StatelessWidget {
  const _TbButton({
    this.icon,
    required this.tooltip,
    this.onTap,
    this.busy = false,
    this.highlighted = false,
  });

  final IconData? icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool busy;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return Tooltip(
      message: tooltip,
      child: _pressable(
        onTap,
        InkResponse(
          onTap: onTap,
          radius: 20,
          child: Padding(
            // 触摸区域别压太扁
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
            child: busy
                ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: p.accent,
                    ),
                  )
                : Icon(icon, size: 19, color: highlighted ? p.accent : p.muted),
          ),
        ),
      ),
    );
  }
}

/// 手机底部操作条上的一个动作：图标在上、字在下，拇指区好点。
class _BottomAction extends StatelessWidget {
  const _BottomAction({
    required this.p,
    required this.icon,
    required this.label,
    required this.onTap,
    this.busy = false,
    this.highlighted = false,
  });

  final AppPalette p;
  final IconData? icon;
  final String label;
  final VoidCallback? onTap;
  final bool busy;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final color = highlighted ? p.accent : p.muted;
    return Tooltip(
      message: label,
      child: _pressable(
        onTap,
        InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  width: 19,
                  height: 19,
                  child: busy
                      ? CircularProgressIndicator(
                          strokeWidth: 1.8,
                          color: p.accent,
                        )
                      : Icon(icon, size: 19, color: color),
                ),
                const SizedBox(height: 2),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 10.5,
                    height: 1.1,
                    color: color,
                    fontWeight: highlighted
                        ? FontWeight.w600
                        : FontWeight.w400,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 「订阅原文 / 网页抓取」切换。只有两套正文都存在时才显示。
class _SourceSwitch extends StatelessWidget {
  const _SourceSwitch({
    required this.source,
    required this.onChanged,
    this.compact = false,
  });

  final ContentSource source;
  final ValueChanged<ContentSource> onChanged;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);

    Widget item(String label, ContentSource value) {
      final active = source == value;
      final chip = Padding(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 6 : 9,
          vertical: 4,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              value == ContentSource.feed
                  ? Icons.rss_feed_rounded
                  : Icons.public_rounded,
              size: compact ? 11 : 12,
              color: active ? p.text : p.muted,
            ),
            SizedBox(width: compact ? 3 : 4),
            Text(
              label,
              style: TextStyle(
                fontSize: compact ? 11.5 : 12,
                color: active ? p.text : p.muted,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ],
        ),
      );
      return Tooltip(
        message: value == ContentSource.feed ? '看订阅原文' : '看网页抓取的正文',
        child: GestureDetector(
          onTap: active ? null : () => onChanged(value),
          child: active ? chip : PressScale(scale: 0.96, child: chip),
        ),
      );
    }

    // 与 _ModeSwitch 同一套样式：灰底胶囊、滑动白色选中 pill
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: p.surfaceAlt,
        borderRadius: BorderRadius.circular(8),
      ),
      child: _SlidingPill(
        selectedIndex: source == ContentSource.feed ? 0 : 1,
        radius: 6,
        children: [
          item('订阅', ContentSource.feed),
          item('网页', ContentSource.web),
        ],
      ),
    );
  }
}
