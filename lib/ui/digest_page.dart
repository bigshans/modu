import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui/forui.dart';

import '../services/ai_digest.dart';
import '../state/providers.dart';
import '../theme.dart';
import 'reader_view.dart';
import 'settings_page.dart';
import 'motion.dart';

/// 打开「AI 日报」独立页面。
void openDigest(BuildContext context) {
  Navigator.of(
    context,
    rootNavigator: true,
  ).push(moduPageRoute(builder: (_) => const DigestPage()));
}

/// AI 日报：按本地日期生成当天所有订阅的摘要，
/// 支持在日报后面继续追问（带搜索/读文章的小 agent）。
class DigestPage extends ConsumerStatefulWidget {
  const DigestPage({super.key});

  @override
  ConsumerState<DigestPage> createState() => _DigestPageState();
}

class _DigestPageState extends ConsumerState<DigestPage> {
  final _qaCtrl = TextEditingController();
  final _scroll = ScrollController();
  bool _restored = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _restored) return;
      _restored = true;
      // 只读缓存，不发请求；没有日报时让用户自己点「生成」
      ref.read(aiDigestProvider.notifier).restore();
      // 页面打开时如果有之前的问答，直接定位到最底下的最新回复
      if (ref.read(aiDigestProvider).qa.isNotEmpty) {
        _scrollToBottom(animate: false);
      }
    });
  }

  @override
  void dispose() {
    _qaCtrl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _openArticle(int id) {
    Navigator.of(context, rootNavigator: true).push(
      moduPageRoute(
        builder: (ctx) => FScaffold(
          childPad: false,
          child: Material(
            color: AppColors.of(ctx).bg,
            child: SafeArea(
              child: ReaderView(
                articleId: id,
                onBack: () => Navigator.of(ctx).pop(),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _pickDate() async {
    final st = ref.read(aiDigestProvider);
    final now = DateTime.now();
    final last = DateTime(now.year, now.month, now.day);
    final first = DateTime(2000);
    final initial = st.date.isAfter(last)
        ? last
        : (st.date.isBefore(first) ? first : st.date);
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: last,
    );
    if (picked == null || !mounted) return;
    _setDate(picked);
  }

  void _scrollToTop() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.jumpTo(0);
    });
  }

  void _scrollToBottom({bool animate = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final target = _scroll.position.maxScrollExtent;
      if (!animate) {
        _scroll.jumpTo(target);
        return;
      }
      unawaited(
        _scroll.animateTo(target, duration: Motion.normal, curve: Motion.ease),
      );
    });
  }

  /// 切日期：从缓存恢复后，有问答就定位到最新回复，没有就回到顶部
  void _setDate(DateTime date) {
    ref.read(aiDigestProvider.notifier).setDate(date);
    if (ref.read(aiDigestProvider).qa.isNotEmpty) {
      _scrollToBottom(animate: false);
    } else {
      _scrollToTop();
    }
  }

  void _sendQuestion() {
    final text = _qaCtrl.text.trim();
    if (text.isEmpty) return;
    _qaCtrl.clear();
    unawaited(ref.read(aiDigestProvider.notifier).ask(text));
    _scrollToBottom();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final st = ref.watch(aiDigestProvider);
    final s = ref.watch(settingsProvider);
    final configured =
        s.openaiBase.trim().isNotEmpty && s.openaiModel.trim().isNotEmpty;
    final today = digestDayOf(DateTime.now());
    final isToday = digestDateKey(st.date) == digestDateKey(today);
    final result = st.result;
    final titles = {for (final a in st.articles) a.id: a.title};
    // 和阅读页保持同一套正文字体 / 字号缩放 / 正文宽度
    // 订阅刷新完成（比如每 30 分钟一次的自动更新）后重新数一下有没有新文章，
    // 有的话在日报上方提示「更新日报」（增量合并，不重新读全天）。
    ref.listen<SyncState>(syncProvider, (prev, next) {
      if ((prev?.refreshing ?? false) && !next.refreshing) {
        ref.read(aiDigestProvider.notifier).refreshNewCount();
      }
    });
    final font = ref.watch(readingFontProvider);
    final scale = ref.watch(readerFontScaleProvider);
    final readerWidth = ref.watch(readerWidthProvider);
    final narrow = MediaQuery.sizeOf(context).width < 600;
    final bodySize = (narrow ? 16.8 : 17.5) * scale;

    final composerVisible =
        configured &&
        result != null &&
        !(st.viewingLatest && st.latestResult != null);
    final canPop = Navigator.canPop(context);
    final backLabel = MaterialLocalizations.of(context).backButtonTooltip;

    return FScaffold(
      childPad: false,
      header: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SafeArea(
            bottom: false,
            child: SizedBox(
              height: 56,
              child: Padding(
                padding: EdgeInsets.fromLTRB(canPop ? 6 : 16, 0, 8, 0),
                child: Row(
                  children: [
                    if (canPop) ...[
                      Tooltip(
                        message: backLabel,
                        child: FButton.icon(
                          variant: FButtonVariant.ghost,
                          size: FButtonSizeVariant.sm,
                          semanticsLabel: backLabel,
                          onPress: () => Navigator.maybePop(context),
                          child: context.theme.icons.arrowLeft(context),
                        ),
                      ),
                      const SizedBox(width: 4),
                    ],
                    Icon(Icons.auto_awesome_rounded, size: 18, color: p.accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'AI 日报',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: p.text,
                        ),
                      ),
                    ),
                    if (result != null)
                      FButton(
                        key: const Key('digest-regenerate-button'),
                        variant: FButtonVariant.ghost,
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: st.loading
                            ? null
                            : () => ref
                                  .read(aiDigestProvider.notifier)
                                  .generate(force: true),
                        prefix: const Icon(Icons.refresh_rounded, size: 16),
                        child: const Text(
                          '重新生成',
                          style: TextStyle(fontSize: 12.5),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          _buildDateBar(p, st, isToday),
          FDivider(
            style: FDividerStyle(color: p.border, padding: EdgeInsets.zero),
          ),
        ],
      ),
      footer: composerVisible
          ? Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(context).bottom,
              ),
              child: _buildComposer(p, st),
            )
          : null,
      child: _buildBody(
        p,
        st,
        configured,
        titles,
        font,
        bodySize,
        scale,
        readerWidth,
        narrow,
      ),
    );
  }

  Widget _buildDateBar(AppPalette p, AiDigestState st, bool isToday) {
    final count = st.articles.isNotEmpty
        ? st.articles.length
        : st.result?.articleIds.length;
    final label = digestDateKey(st.date);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 2, 8, 2),
      child: Column(
        children: [
          Row(
            children: [
              Tooltip(
                message: '前一天',
                child: FButton.icon(
                  key: const Key('digest-prev-day'),
                  variant: FButtonVariant.ghost,
                  size: FButtonSizeVariant.sm,
                  onPress: st.loading
                      ? null
                      : () => _setDate(
                          DateTime(
                            st.date.year,
                            st.date.month,
                            st.date.day - 1,
                          ),
                        ),
                  child: context.theme.icons.chevronLeft(context),
                ),
              ),
              Expanded(
                child: FTappable(
                  key: const Key('digest-date-label'),
                  onPress: st.loading ? null : _pickDate,
                  builder: (context, variants, child) {
                    final hovered = variants.contains(FTappableVariant.hovered);
                    final pressed = variants.contains(FTappableVariant.pressed);
                    return AnimatedContainer(
                      duration: Motion.hover,
                      curve: Motion.colorEase,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: pressed
                            ? p.accent.withValues(alpha: 0.085)
                            : hovered
                            ? p.accent.withValues(alpha: 0.05)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: child,
                    );
                  },
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconTheme(
                        data: IconThemeData(size: 13, color: p.muted),
                        child: context.theme.icons.calendar(context),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: p.text,
                        ),
                      ),
                      if (isToday) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: p.accent.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '今天',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: p.accent,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              Tooltip(
                message: '后一天',
                child: FButton.icon(
                  key: const Key('digest-next-day'),
                  variant: FButtonVariant.ghost,
                  size: FButtonSizeVariant.sm,
                  onPress: (st.loading || isToday)
                      ? null
                      : () => _setDate(
                          DateTime(
                            st.date.year,
                            st.date.month,
                            st.date.day + 1,
                          ),
                        ),
                  child: context.theme.icons.chevronRight(context),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 8, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    count == null ? '' : '共 $count 篇',
                    style: TextStyle(fontSize: 12, color: p.muted),
                  ),
                ),
                if (!isToday)
                  FButton(
                    key: const Key('digest-today-button'),
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: st.loading ? null : () => _setDate(DateTime.now()),
                    child: const Text('回到今天', style: TextStyle(fontSize: 12)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(
    AppPalette p,
    AiDigestState st,
    bool configured,
    Map<int, String> titles,
    FontSpec font,
    double bodySize,
    double scale,
    ReaderWidth readerWidth,
    bool narrow,
  ) {
    final String stateKey;
    if (!configured) {
      stateKey = 'unconfigured';
    } else if (st.loading) {
      stateKey = 'loading';
    } else if (st.error != null && st.result == null) {
      stateKey = 'error';
    } else if (st.result == null) {
      stateKey = 'empty';
    } else {
      stateKey = 'result';
    }
    final body = switch (stateKey) {
      'unconfigured' => _Hint(
        icon: Icons.key_rounded,
        title: '还没有配置 AI 供应商',
        message: '到「设置 → 翻译与 AI」填好接口地址和模型，就能生成日报和问答了。',
        actionLabel: '去设置',
        actionKey: const Key('digest-open-settings'),
        onAction: () => openSettings(context),
      ),
      'loading' => _buildProgress(p, st),
      'error' => _Hint(
        icon: Icons.error_outline_rounded,
        title: '生成失败了',
        message: st.error!,
        actionLabel: '重试',
        actionKey: const Key('digest-retry-button'),
        onAction: () => ref.read(aiDigestProvider.notifier).generate(),
      ),
      'empty' => _Hint(
        icon: Icons.auto_awesome_rounded,
        title: st.unreadOnly ? '这一天还没有未读文章的日报' : '这一天还没有日报',
        message: '点下面的按钮，让 AI 把这一天订阅里的文章看一遍，挑出值得看的，再陪你追问。',
        actionLabel: '生成日报',
        actionKey: const Key('digest-generate-button'),
        onAction: () => ref.read(aiDigestProvider.notifier).generate(),
      ),
      _ => _buildResult(
        p,
        st,
        st.result!,
        titles,
        font,
        bodySize,
        scale,
        readerWidth,
        narrow,
      ),
    };
    return _EnterFade(key: ValueKey(stateKey), child: body);
  }

  Widget _buildProgress(AppPalette p, AiDigestState st) {
    final prog = st.progress;
    final isReduce = prog?.phase == 'reduce';
    final track = BoxDecoration(
      color: p.surfaceAlt,
      borderRadius: BorderRadius.circular(999),
    );
    final fill = BoxDecoration(
      color: p.accent,
      borderRadius: BorderRadius.circular(999),
    );
    const barConstraints = BoxConstraints.tightFor(height: 5);
    final fraction = prog?.fraction;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 260,
              child: fraction == null
                  ? FProgress(
                      style: FProgressStyle(
                        trackDecoration: track,
                        fillDecoration: fill,
                        constraints: barConstraints,
                      ),
                    )
                  : FDeterminateProgress(
                      value: fraction,
                      style: FDeterminateProgressStyle(
                        trackDecoration: track,
                        fillDecoration: fill,
                        constraints: barConstraints,
                        motion: const FDeterminateProgressMotion(
                          duration: Motion.normal,
                          curve: Motion.ease,
                        ),
                      ),
                    ),
            ),
            const SizedBox(height: 16),
            Text(
              prog?.message ?? '正在准备…',
              style: TextStyle(fontSize: 13.5, color: p.text),
              textAlign: TextAlign.center,
            ),
            if (prog != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  isReduce ? '把速览汇总成一份日报' : '分批阅读 ${prog.done}/${prog.total} 批',
                  style: TextStyle(fontSize: 12, color: p.muted),
                ),
              ),
            const SizedBox(height: 14),
            FButton(
              key: const Key('digest-cancel-button'),
              variant: FButtonVariant.ghost,
              size: FButtonSizeVariant.sm,
              mainAxisSize: MainAxisSize.min,
              onPress: () => ref.read(aiDigestProvider.notifier).cancel(),
              child: const Text('取消'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildResult(
    AppPalette p,
    AiDigestState st,
    DigestResult result,
    Map<int, String> titles,
    FontSpec font,
    double bodySize,
    double scale,
    ReaderWidth readerWidth,
    bool narrow,
  ) {
    final time = DateTime.fromMillisecondsSinceEpoch(result.generatedAt);
    final hhmm =
        '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
    final meta = [
      '${result.articleIds.length} 篇',
      if (result.batchCount > 0) '${result.batchCount} 批',
      if (result.incremental) '增量合并',
      if (result.model.isNotEmpty) result.model,
      hhmm,
    ].join(' · ');

    final maxWidth = readerWidth.auto ? double.infinity : readerWidth.width;
    final hPad = narrow ? 14.0 : 32.0;

    return ListView(
      key: const Key('digest-scroll'),
      controller: _scroll,
      padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 32),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.auto_awesome_rounded, size: 13, color: p.muted),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        meta,
                        style: TextStyle(fontSize: 11.5, color: p.muted),
                      ),
                    ),
                  ],
                ),
                if (result.warnings.isNotEmpty)
                  Container(
                    margin: const EdgeInsets.only(top: 10),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: p.surfaceAlt,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: p.border.withValues(alpha: 0.7),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final w in result.warnings)
                          Text(
                            '· $w',
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.5,
                              color: p.muted,
                            ),
                          ),
                      ],
                    ),
                  ),
                if (st.newCount > 0) _buildNewArticlesBar(p, st),
                if (st.latestLoading)
                  Container(
                    margin: const EdgeInsets.only(top: 10),
                    padding: const EdgeInsets.fromLTRB(14, 9, 8, 9),
                    decoration: BoxDecoration(
                      color: p.surfaceAlt,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: p.border.withValues(alpha: 0.7),
                      ),
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 14,
                          height: 14,
                          child: FCircularProgress(
                            style: FCircularProgressStyle(
                              iconStyle: IconThemeData(
                                color: p.accent,
                                size: 14,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            st.progress?.message ?? '正在总结最新文章…',
                            style: TextStyle(fontSize: 12.5, color: p.text),
                          ),
                        ),
                        FButton(
                          key: const Key('digest-latest-cancel'),
                          variant: FButtonVariant.ghost,
                          size: FButtonSizeVariant.xs,
                          mainAxisSize: MainAxisSize.min,
                          onPress: () =>
                              ref.read(aiDigestProvider.notifier).cancel(),
                          child: const Text(
                            '取消',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (st.latestError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      st.latestError!,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                const SizedBox(height: 10),
                if (st.viewingLatest && st.latestResult != null)
                  _buildLatestSection(
                    p,
                    st.latestResult!,
                    font,
                    bodySize,
                    scale,
                    titles,
                  )
                else ...[
                  SelectionArea(
                    child: _DigestMarkdown(
                      key: const Key('digest-markdown'),
                      text: result.content,
                      onOpenArticle: _openArticle,
                      font: font,
                      bodySize: bodySize,
                      scale: scale,
                      titles: titles,
                      sectionCards: true,
                    ),
                  ),
                  const SizedBox(height: 4),
                  _AllArticles(
                    articles: st.articles,
                    onOpen: _openArticle,
                    p: p,
                  ),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Expanded(child: _SectionLabel(p, '继续问')),
                      if (st.qa.isNotEmpty)
                        FButton(
                          key: const Key('digest-qa-clear'),
                          variant: FButtonVariant.ghost,
                          size: FButtonSizeVariant.xs,
                          mainAxisSize: MainAxisSize.min,
                          onPress: () =>
                              ref.read(aiDigestProvider.notifier).clearQa(),
                          child: const Text(
                            '清空对话',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                    ],
                  ),
                  if (st.qa.isEmpty)
                    _buildSuggestions(p, st, result)
                  else
                    const SizedBox(height: 2),
                  for (var i = 0; i < st.qa.length; i++)
                    _EnterFade(
                      child: _QaBubble(
                        key: ValueKey('digest-qa-$i'),
                        message: st.qa[i],
                        onOpenArticle: _openArticle,
                        font: font,
                        bodySize: bodySize,
                        scale: scale,
                        titles: titles,
                      ),
                    ),
                  if (st.asking)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 14,
                            height: 14,
                            child: FCircularProgress(
                              style: FCircularProgressStyle(
                                iconStyle: IconThemeData(
                                  color: p.accent,
                                  size: 14,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            st.toolHint ?? '正在思考…',
                            style: TextStyle(fontSize: 12.5, color: p.muted),
                          ),
                        ],
                      ),
                    ),
                  if (st.qaError != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        st.qaError!,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// 有新文章时顶部的提示条：可以「只看最新」（不合并）或者「更新日报」（合并）。
  Widget _buildNewArticlesBar(AppPalette p, AiDigestState st) {
    final hasLatest = st.latestResult != null;
    final busy = st.loading || st.latestLoading;
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 8),
      decoration: BoxDecoration(
        color: p.accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.accent.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.new_releases_outlined, size: 16, color: p.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '有 ${st.newCount} 篇新文章还没并入日报',
                  style: TextStyle(fontSize: 12.5, color: p.text),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              FButton(
                key: const Key('digest-latest-button'),
                variant: FButtonVariant.ghost,
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                onPress: busy
                    ? null
                    : () {
                        final n = ref.read(aiDigestProvider.notifier);
                        if (ref.read(aiDigestProvider).latestResult != null) {
                          n.showLatest();
                        } else {
                          unawaited(n.generateLatest());
                        }
                      },
                child: Text(
                  hasLatest ? '看最新' : '只看最新',
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
              const SizedBox(width: 4),
              FButton(
                key: const Key('digest-update-button'),
                variant: FButtonVariant.secondary,
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                onPress: busy
                    ? null
                    : () => ref.read(aiDigestProvider.notifier).generate(),
                child: const Text(
                  '更新日报',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 「只看最新」视图：只展示新加入文章的总结，不修改全天日报。
  Widget _buildLatestSection(
    AppPalette p,
    DigestResult latest,
    FontSpec font,
    double bodySize,
    double scale,
    Map<int, String> titles,
  ) {
    final time = DateTime.fromMillisecondsSinceEpoch(latest.generatedAt);
    final hhmm =
        '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(Icons.new_releases_outlined, size: 15, color: p.accent),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                '只看最新 · ${latest.articleIds.length} 篇 · $hhmm',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: p.text,
                ),
              ),
            ),
            FButton(
              key: const Key('digest-show-all-button'),
              variant: FButtonVariant.ghost,
              size: FButtonSizeVariant.xs,
              mainAxisSize: MainAxisSize.min,
              onPress: () => ref.read(aiDigestProvider.notifier).showAll(),
              child: const Text('看全天日报', style: TextStyle(fontSize: 12.5)),
            ),
          ],
        ),
        const SizedBox(height: 4),
        SelectionArea(
          child: _DigestMarkdown(
            key: const Key('digest-latest-markdown'),
            text: latest.content,
            onOpenArticle: _openArticle,
            font: font,
            bodySize: bodySize,
            scale: scale,
            titles: titles,
            sectionCards: true,
          ),
        ),
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerLeft,
          child: FButton(
            key: const Key('digest-show-all-button-bottom'),
            variant: FButtonVariant.ghost,
            size: FButtonSizeVariant.sm,
            mainAxisSize: MainAxisSize.min,
            onPress: () => ref.read(aiDigestProvider.notifier).showAll(),
            prefix: const Icon(Icons.article_outlined, size: 16),
            child: const Text('看全天日报', style: TextStyle(fontSize: 12.5)),
          ),
        ),
      ],
    );
  }

  Widget _buildSuggestions(
    AppPalette p,
    AiDigestState st,
    DigestResult result,
  ) {
    final suggestions = digestSuggestionQuestions(
      result,
      articles: st.articles,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final q in suggestions)
            FTappable(
              key: ValueKey('digest-suggestion-$q'),
              onPress: () {
                unawaited(ref.read(aiDigestProvider.notifier).ask(q));
                _scrollToBottom();
              },
              builder: (context, variants, child) {
                final hovered = variants.contains(FTappableVariant.hovered);
                final pressed = variants.contains(FTappableVariant.pressed);
                return AnimatedContainer(
                  duration: Motion.hover,
                  curve: Motion.colorEase,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: pressed
                        ? p.accent.withValues(alpha: 0.09)
                        : hovered
                        ? Color.alphaBlend(
                            p.accent.withValues(alpha: 0.05),
                            p.surface,
                          )
                        : p.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: hovered
                          ? p.accent.withValues(alpha: 0.35)
                          : p.border.withValues(alpha: 0.7),
                    ),
                  ),
                  child: child,
                );
              },
              child: Text(q, style: TextStyle(fontSize: 12.5, color: p.text)),
            ),
        ],
      ),
    );
  }

  Widget _buildComposer(AppPalette p, AiDigestState st) {
    return Material(
      color: p.surface,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: FTextField(
                  key: const Key('digest-qa-field'),
                  control: FTextFieldControl.managed(controller: _qaCtrl),
                  readOnly: st.asking,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.send,
                  onSubmit: (_) => _sendQuestion(),
                  hint: st.asking
                      ? (st.toolHint ?? '正在思考…')
                      : '继续问，比如：今天最值得看的是什么？',
                ),
              ),
              const SizedBox(width: 8),
              FButton.icon(
                key: const Key('digest-qa-send'),
                variant: FButtonVariant.primary,
                size: FButtonSizeVariant.sm,
                onPress: st.asking ? null : _sendQuestion,
                child: const Icon(Icons.arrow_upward_rounded, size: 18),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- 小部件

class _Hint extends StatelessWidget {
  const _Hint({
    required this.icon,
    required this.title,
    required this.message,
    required this.actionLabel,
    required this.onAction,
    this.actionKey,
  });

  final IconData icon;
  final String title;
  final String message;
  final String actionLabel;
  final VoidCallback onAction;
  final Key? actionKey;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: p.accent.withValues(alpha: 0.10),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, size: 22, color: p.accent),
              ),
              const SizedBox(height: 16),
              Text(
                title,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: p.text,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                message,
                style: TextStyle(fontSize: 13, height: 1.6, color: p.muted),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 18),
              FButton(
                key: actionKey,
                size: FButtonSizeVariant.sm,
                mainAxisSize: MainAxisSize.min,
                onPress: onAction,
                child: Text(actionLabel),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.p, this.text);
  final AppPalette p;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6, top: 4),
    child: Row(
      children: [
        Container(
          width: 3,
          height: 12,
          decoration: BoxDecoration(
            color: p.accent.withValues(alpha: 0.7),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          text,
          style: TextStyle(
            fontSize: 12,
            letterSpacing: 0.4,
            fontWeight: FontWeight.w700,
            color: p.muted,
          ),
        ),
      ],
    ),
  );
}

class _ArticleRow extends StatelessWidget {
  const _ArticleRow({
    super.key,
    required this.title,
    required this.feed,
    required this.onTap,
  });

  final String title;
  final String feed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return FTappable(
      onPress: onTap,
      builder: (context, variants, child) {
        final hovered = variants.contains(FTappableVariant.hovered);
        final pressed = variants.contains(FTappableVariant.pressed);
        return AnimatedContainer(
          duration: Motion.hover,
          curve: Motion.colorEase,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          decoration: BoxDecoration(
            color: pressed
                ? p.accent.withValues(alpha: 0.075)
                : hovered
                ? p.accent.withValues(alpha: 0.045)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: child,
        );
      },
      child: Row(
        children: [
          IconTheme(
            data: IconThemeData(size: 15, color: p.muted),
            child: const Icon(Icons.article_outlined),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, height: 1.4, color: p.text),
                ),
                if (feed.isNotEmpty)
                  Text(feed, style: TextStyle(fontSize: 11, color: p.muted)),
              ],
            ),
          ),
          IconTheme(
            data: IconThemeData(
              size: 16,
              color: p.muted.withValues(alpha: 0.6),
            ),
            child: context.theme.icons.chevronRight(context),
          ),
        ],
      ),
    );
  }
}

class _AllArticles extends StatefulWidget {
  const _AllArticles({
    required this.articles,
    required this.onOpen,
    required this.p,
  });

  final List<DigestArticle> articles;
  final ValueChanged<int> onOpen;
  final AppPalette p;

  @override
  State<_AllArticles> createState() => _AllArticlesState();
}

class _AllArticlesState extends State<_AllArticles> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final p = widget.p;
    if (widget.articles.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FTappable(
          key: const Key('digest-all-articles-toggle'),
          onPress: () => setState(() => _open = !_open),
          builder: (context, variants, child) {
            final hovered = variants.contains(FTappableVariant.hovered);
            final pressed = variants.contains(FTappableVariant.pressed);
            return AnimatedContainer(
              duration: Motion.hover,
              curve: Motion.colorEase,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              decoration: BoxDecoration(
                color: pressed
                    ? p.accent.withValues(alpha: 0.075)
                    : hovered
                    ? p.accent.withValues(alpha: 0.045)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
              ),
              child: child,
            );
          },
          child: Row(
            children: [
              IconTheme(
                data: IconThemeData(size: 15, color: p.muted),
                child: const Icon(Icons.list_alt_rounded),
              ),
              const SizedBox(width: 7),
              Text(
                '当天全部文章（${widget.articles.length}）',
                style: TextStyle(
                  fontSize: 12,
                  letterSpacing: 0.4,
                  fontWeight: FontWeight.w700,
                  color: p.muted,
                ),
              ),
              const Spacer(),
              AnimatedRotation(
                turns: _open ? 0.5 : 0,
                duration: Motion.row,
                curve: Motion.ease,
                child: IconTheme(
                  data: IconThemeData(size: 18, color: p.muted),
                  child: context.theme.icons.chevronDown(context),
                ),
              ),
            ],
          ),
        ),
        AnimatedSize(
          duration: Motion.row,
          curve: Motion.ease,
          alignment: Alignment.topCenter,
          child: !_open
              ? const SizedBox(width: double.infinity)
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < widget.articles.length; i++) ...[
                      _ArticleRow(
                        key: ValueKey(
                          'digest-all-article-${widget.articles[i].id}',
                        ),
                        title: widget.articles[i].title,
                        feed: widget.articles[i].feedTitle,
                        onTap: () => widget.onOpen(widget.articles[i].id),
                      ),
                      if (i < widget.articles.length - 1)
                        FDivider(
                          style: FDividerStyle(
                            color: p.border,
                            padding: const EdgeInsets.only(left: 29),
                          ),
                        ),
                    ],
                  ],
                ),
        ),
      ],
    );
  }
}

class _QaBubble extends StatelessWidget {
  const _QaBubble({
    super.key,
    required this.message,
    required this.onOpenArticle,
    required this.font,
    required this.bodySize,
    required this.scale,
    required this.titles,
  });

  final DigestQaMessage message;
  final ValueChanged<int> onOpenArticle;
  final FontSpec font;
  final double bodySize;
  final double scale;
  final Map<int, String> titles;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    if (message.role == 'user') {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          margin: const EdgeInsets.only(top: 8, bottom: 4, left: 36),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: p.accent.withValues(alpha: 0.12),
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(12),
              topRight: Radius.circular(12),
              bottomLeft: Radius.circular(12),
              bottomRight: Radius.circular(4),
            ),
          ),
          child: Text(
            message.content,
            style: TextStyle(fontSize: 13.5, height: 1.5, color: p.text),
          ),
        ),
      );
    }
    return _DigestCard(
      margin: const EdgeInsets.only(top: 6, bottom: 6),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: SelectionArea(
        child: _DigestMarkdown(
          text: message.content,
          onOpenArticle: onOpenArticle,
          font: font,
          bodySize: bodySize,
          scale: scale,
          titles: titles,
        ),
      ),
    );
  }
}

/// 轻量 Markdown 渲染：标题 / 列表 / 粗体 / 行内代码 / 代码块 / 段落，
/// 排版沿用阅读页的正文字体、字号和行高；
/// 日报里的 `[#id]` 会显示成对应文章的标题标签（可点击打开原文）。
///
/// [sectionCards] 为 true 时，每个 `#` / `##` 大标题连同它下面的内容包成一张卡片。
class _DigestMarkdown extends StatelessWidget {
  const _DigestMarkdown({
    super.key,
    required this.text,
    required this.onOpenArticle,
    required this.font,
    required this.bodySize,
    required this.scale,
    required this.titles,
    this.sectionCards = false,
  });

  final String text;
  final ValueChanged<int> onOpenArticle;
  final FontSpec font;
  final double bodySize;
  final double scale;
  final Map<int, String> titles;
  final bool sectionCards;

  bool _isSpecial(String t) =>
      t.startsWith('```') ||
      RegExp(r'^#{1,4}\s+').hasMatch(t) ||
      RegExp(r'^([-*•])\s+').hasMatch(t) ||
      RegExp(r'^\d+[.、)]\s+').hasMatch(t) ||
      RegExp(r'^(-{3,}|\*{3,})$').hasMatch(t);

  Widget _heading(AppPalette p, String title, int level) => Text(
    title,
    style: TextStyle(
      fontFamily: font.family,
      fontFamilyFallback: font.fallback,
      fontSize: switch (level) {
        1 => bodySize * 1.32,
        2 => bodySize * 1.14,
        3 => bodySize,
        _ => bodySize * 0.94,
      },
      fontWeight: level <= 3 ? FontWeight.w700 : FontWeight.w600,
      height: 1.4,
      color: p.text,
    ),
  );

  Widget _card(AppPalette p, List<Widget> children, {double top = 14}) =>
      _DigestCard(
        margin: const EdgeInsets.only(bottom: 12),
        padding: EdgeInsets.fromLTRB(18, top, 18, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);

    // 先把内容解析成「小节」：每个一级/二级标题开始新的一节
    final sections = <_MdSection>[];
    var current = _MdSection();
    void pushBlock(Widget w) => current.children.add(w);
    void endSection() {
      if (current.heading != null || current.children.isNotEmpty) {
        sections.add(current);
      }
      current = _MdSection();
    }

    final lines = text.replaceAll('\r\n', '\n').split('\n');
    var i = 0;
    while (i < lines.length) {
      final trimmed = lines[i].trim();
      if (trimmed.isEmpty) {
        i++;
        continue;
      }
      if (trimmed.startsWith('```')) {
        final buf = StringBuffer();
        i++;
        while (i < lines.length && !lines[i].trim().startsWith('```')) {
          buf.writeln(lines[i]);
          i++;
        }
        if (i < lines.length) i++;
        final code = buf.toString().trimRight();
        if (code.isNotEmpty) {
          pushBlock(
            Container(
              margin: const EdgeInsets.symmetric(vertical: 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: p.surfaceAlt,
                borderRadius: BorderRadius.circular(10),
              ),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Text(
                  code,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 13 * scale,
                    height: 1.5,
                    color: p.text,
                  ),
                ),
              ),
            ),
          );
        }
        continue;
      }
      final heading = RegExp(r'^(#{1,4})\s+(.*)$').firstMatch(trimmed);
      if (heading != null) {
        final level = heading.group(1)!.length;
        final title = heading.group(2)!.replaceAll('**', '').trim();
        if (level <= 2) {
          endSection();
          current = _MdSection(heading: title, level: level);
        } else {
          pushBlock(
            Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 4),
              child: _heading(p, title, level),
            ),
          );
        }
        i++;
        continue;
      }
      if (RegExp(r'^(-{3,}|\*{3,})$').hasMatch(trimmed)) {
        pushBlock(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: FDivider(
              style: FDividerStyle(color: p.border, padding: EdgeInsets.zero),
            ),
          ),
        );
        i++;
        continue;
      }
      final bullet = RegExp(r'^([-*•])\s+(.*)$').firstMatch(trimmed);
      if (bullet != null) {
        pushBlock(
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: EdgeInsets.only(top: bodySize * 0.72),
                  child: Container(
                    width: 4.5,
                    height: 4.5,
                    decoration: BoxDecoration(
                      color: p.muted,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _RichLine(
                    text: bullet.group(2)!,
                    onOpenArticle: onOpenArticle,
                    font: font,
                    bodySize: bodySize,
                    scale: scale,
                    titles: titles,
                  ),
                ),
              ],
            ),
          ),
        );
        i++;
        continue;
      }
      final numbered = RegExp(r'^(\d+)[.、)]\s+(.*)$').firstMatch(trimmed);
      if (numbered != null) {
        pushBlock(
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: bodySize * 1.2,
                  child: Text(
                    '${numbered.group(1)}.',
                    style: TextStyle(
                      fontFamily: font.family,
                      fontFamilyFallback: font.fallback,
                      fontSize: bodySize,
                      height: 1.65,
                      fontWeight: FontWeight.w600,
                      color: p.muted,
                    ),
                  ),
                ),
                Expanded(
                  child: _RichLine(
                    text: numbered.group(2)!,
                    onOpenArticle: onOpenArticle,
                    font: font,
                    bodySize: bodySize,
                    scale: scale,
                    titles: titles,
                  ),
                ),
              ],
            ),
          ),
        );
        i++;
        continue;
      }
      // 普通段落：连续的普通行合并成一段
      final buf = StringBuffer(trimmed.replaceFirst(RegExp(r'^>\s?'), ''));
      i++;
      while (i < lines.length &&
          lines[i].trim().isNotEmpty &&
          !_isSpecial(lines[i].trim())) {
        buf.write(' ');
        buf.write(lines[i].trim());
        i++;
      }
      pushBlock(
        Padding(
          padding: const EdgeInsets.only(top: 5, bottom: 5),
          child: _RichLine(
            text: buf.toString(),
            onOpenArticle: onOpenArticle,
            font: font,
            bodySize: bodySize,
            scale: scale,
            titles: titles,
          ),
        ),
      );
    }
    endSection();

    if (!sectionCards) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final sec in sections) ...[
            if (sec.heading != null)
              Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 4),
                child: _heading(p, sec.heading!, sec.level),
              ),
            ...sec.children,
          ],
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final sec in sections)
          _card(p, [
            if (sec.heading != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _heading(p, sec.heading!, sec.level),
              ),
            ...sec.children,
          ], top: 16),
      ],
    );
  }
}

class _MdSection {
  _MdSection({this.heading, this.level = 2});
  String? heading;
  int level;
  final List<Widget> children = [];
}

/// 一行带行内格式的文本：`**粗体**`、`` `代码` ``、
/// `[#id]`（显示成文章标题标签，点击打开原文）。
class _RichLine extends StatelessWidget {
  const _RichLine({
    required this.text,
    required this.onOpenArticle,
    required this.font,
    required this.bodySize,
    required this.scale,
    required this.titles,
  });

  final String text;
  final ValueChanged<int> onOpenArticle;
  final FontSpec font;
  final double bodySize;
  final double scale;
  final Map<int, String> titles;

  String _shortTitle(int? id) {
    final title = (id == null ? null : titles[id])?.trim() ?? '';
    if (title.isEmpty) return id == null ? '' : '文章 $id';
    final runes = title.runes.toList(growable: false);
    if (runes.length <= 12) return title;
    return '${String.fromCharCodes(runes.take(12))}…';
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final base = TextStyle(
      fontFamily: font.family,
      fontFamilyFallback: font.fallback,
      fontSize: bodySize,
      height: 1.65,
      color: p.text,
    );
    final spans = <InlineSpan>[];
    final re = RegExp(r'\*\*(.+?)\*\*|`([^`]+)`|\[#(\d+)\]');
    var last = 0;
    for (final m in re.allMatches(text)) {
      if (m.start > last) {
        spans.add(TextSpan(text: text.substring(last, m.start)));
      }
      final bold = m.group(1);
      final code = m.group(2);
      final cite = m.group(3);
      if (bold != null) {
        spans.add(
          TextSpan(
            text: bold,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        );
      } else if (code != null) {
        spans.add(
          TextSpan(
            text: code,
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: bodySize * 0.9,
              backgroundColor: p.surfaceAlt,
            ),
          ),
        );
      } else if (cite != null) {
        final id = int.tryParse(cite);
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: FTappable(
              onPress: id == null ? null : () => onOpenArticle(id),
              builder: (context, variants, child) {
                final hovered = variants.contains(FTappableVariant.hovered);
                final pressed = variants.contains(FTappableVariant.pressed);
                return AnimatedContainer(
                  duration: Motion.hover,
                  curve: Motion.colorEase,
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: pressed
                        ? p.accent.withValues(alpha: 0.18)
                        : hovered
                        ? p.accent.withValues(alpha: 0.145)
                        : p.accent.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: p.accent.withValues(alpha: hovered ? 0.45 : 0.28),
                    ),
                  ),
                  child: child,
                );
              },
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.link_rounded, size: 11, color: p.accent),
                  const SizedBox(width: 3),
                  Text(
                    _shortTitle(id),
                    style: TextStyle(
                      fontSize: 11.5 * scale,
                      height: 1.25,
                      fontWeight: FontWeight.w500,
                      color: p.accent,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }
      last = m.end;
    }
    if (last < text.length) {
      spans.add(TextSpan(text: text.substring(last)));
    }
    return Text.rich(TextSpan(style: base, children: spans));
  }
}

/// 新挂载时播一次淡入 + 上浮，内容稳定后不再重播。
class _EnterFade extends StatefulWidget {
  const _EnterFade({super.key, required this.child});

  final Widget child;

  @override
  State<_EnterFade> createState() => _EnterFadeState();
}

class _EnterFadeState extends State<_EnterFade>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: Motion.normal,
  )..forward();
  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _controller,
    curve: Motion.ease,
  );

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _curve,
    child: widget.child,
    builder: (context, child) {
      final v = _curve.value.clamp(0.0, 1.0);
      return Opacity(
        opacity: v,
        child: Transform.translate(
          offset: Offset(0, 5 * (1 - v)),
          child: child,
        ),
      );
    },
  );
}

/// 卡片：12px 圆角 + 1px hairline，无重阴影；hover 只轻微挪一下底色和描边。
class _DigestCard extends StatefulWidget {
  const _DigestCard({
    required this.child,
    this.margin = EdgeInsets.zero,
    this.padding = EdgeInsets.zero,
  });

  final Widget child;
  final EdgeInsetsGeometry margin;
  final EdgeInsetsGeometry padding;

  @override
  State<_DigestCard> createState() => _DigestCardState();
}

class _DigestCardState extends State<_DigestCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: Motion.hover,
        curve: Motion.colorEase,
        margin: widget.margin,
        padding: widget.padding,
        decoration: BoxDecoration(
          color: _hover
              ? Color.alphaBlend(p.accent.withValues(alpha: 0.03), p.surface)
              : p.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: _hover
                ? p.accent.withValues(alpha: 0.26)
                : p.border.withValues(alpha: 0.7),
          ),
        ),
        child: widget.child,
      ),
    );
  }
}
