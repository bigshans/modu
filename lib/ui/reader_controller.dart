import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../data/db.dart';
import '../data/extractor.dart';
import '../data/details_markup.dart';
import '../data/models.dart';
import '../data/readability.dart';
import '../services/ai_summary.dart';
import '../services/diag.dart';
import '../services/net.dart';
import '../services/rsshub.dart';
import '../services/translation.dart';
import '../state/providers.dart';

enum ReaderMode { original, translated, bilingual }

/// 单篇文章的阅读状态：两套正文（订阅源 / 网页抓取）+ 翻译。
/// 生命周期跟着阅读面板走，所以直接用一个 ChangeNotifier。
class ReaderController extends ChangeNotifier {
  ReaderController({
    required this.db,
    required this.service,
    required this.article,
    required this.targetLang,
    required ReaderMode initialMode,
    this.bilingualPreferred = false,
    this.fetchPolicy = FetchPolicy.auto,
    this.onArticleUpdated,
    this.summarizer,
    this.summaryMinChars = 200,
  }) : mode = initialMode {
    source = article.effectiveSource;
    feedBlocks = article.blocksFor(ContentSource.feed);
    webBlocks = article.blocksFor(ContentSource.web);
  }

  final Db db;
  final TranslationService service;

  /// AI 摘要配置；设置改了之后由外层更新引用
  AiSummarizer? summarizer;

  /// 正文少于这个字数就不生成摘要（0 = 不限制）
  int summaryMinChars;

  /// 目标语言；订阅单独设了就会在 _applyFeedOverrides 里被改写
  String targetLang;
  final void Function(Article)? onArticleUpdated;

  /// 全局的抓正文策略；订阅自己指定了就以订阅为准（见 effectivePolicy）
  FetchPolicy fetchPolicy;

  /// 用户是否偏好双语对照（全局设置 + 订阅覆盖）
  bool bilingualPreferred;

  /// 这篇文章所属订阅的策略：代理方式 + 是否覆盖全局抓取策略
  ProxyMode proxyMode = ProxyMode.auto;
  FetchPolicy? feedPolicyOverride;

  /// 订阅的翻译显示方式覆盖（null = 跟随全局）
  String? _feedTranslateMode;

  /// 这个订阅要不要自动翻译
  bool get autoTranslateAllowed => _feedTranslateMode != 'off';

  Article article;

  List<Block> feedBlocks = const [];
  List<Block> webBlocks = const [];
  ContentSource source = ContentSource.feed;

  Map<int, String> translations = {};

  ReaderMode mode;
  bool extracting = false;
  bool translating = false;
  String? extractError;
  String? translateError;

  /// AI 摘要：正文内容变化后按缓存 key 重新匹配
  String? aiSummary;
  bool summarizing = false;
  String? summaryError;

  /// 抓正文失败的原因，决定 UI 给「重试」还是「在浏览器打开」
  FetchFailure? extractFailure;

  /// 中性提示（不是错误），比如「网页版反而更短」
  String? notice;
  TranslationProgress progress = const TranslationProgress();
  bool fromCache = false;

  bool _translatedOnce = false;
  bool _disposed = false;

  /// 当前显示的块
  List<Block> get blocks => source == ContentSource.web ? webBlocks : feedBlocks;

  bool get hasContent => blocks.isNotEmpty;

  /// 正文有没有译文。注意标题译文存在 -1 这条里（列表翻译会先写它），
  /// 不能算进来，否则列表翻过标题后正文就再也不会自动翻了
  bool get hasTranslation => translations.keys.any((i) => i >= 0);

  /// 两套都有才能切
  bool get canSwitchSource => feedBlocks.isNotEmpty && webBlocks.isNotEmpty;

  /// 当前这套是不是 feed 给的（决定工具栏按钮文案）
  bool get fromFeed => source == ContentSource.feed;

  void _emit() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  // ------------------------------------------------------------------ 加载

  /// 订阅级别的设置优先于全局设置
  /// 首帧前同步恢复缓存里的阅读模式/译文/摘要，避免页面先按原文画一帧、
  /// 异步 load() 回来后又快速切到译文/双语（或反之）。
  void primeCache() {
    _applyFeedOverrides(persist: false);
    if (_feedTranslateMode == null) {
      mode = switch (article.viewMode) {
        'translated' => ReaderMode.translated,
        'bilingual' => ReaderMode.bilingual,
        _ => ReaderMode.original,
      };
    }
    translations = _loadTranslations();
    _hydrateTitleTranslation();
    _restoreSummary();
  }

  void _applyFeedOverrides({bool persist = true}) {
    final feed = db.feed(article.feedId);
    if (feed == null) return;
    proxyMode = ProxyMode.fromName(feed.proxyMode);
    feedPolicyOverride = switch (feed.fetchPolicy) {
      'always' => FetchPolicy.always,
      'never' => FetchPolicy.never,
      _ => null,
    };

    // RSSHub 自己生成的页面（例如 /telegram/channel）不是能读的文章，
    // 去爬只会抓回一堆导航；这种链接直接用订阅内容
    final base = feed.rsshubBase;
    final link = article.url;
    if (base != null && link != null && RssHub.matchBase(link, [base]) != null) {
      feedPolicyOverride = FetchPolicy.never;
    }

    // 翻译：语言和显示方式都可以按订阅覆盖
    final lang = feed.translateLang;
    if (lang != null && lang.isNotEmpty) targetLang = lang;

    _feedTranslateMode = switch (feed.translateMode) {
      'bilingual' => 'bilingual',
      'translated' => 'translated',
      'off' => 'off',
      _ => null, // auto = 跟随全局
    };
    switch (_feedTranslateMode) {
      case 'bilingual':
        bilingualPreferred = true;
        mode = ReaderMode.bilingual;
      case 'translated':
        bilingualPreferred = false;
        mode = ReaderMode.translated;
      case 'off':
        mode = ReaderMode.original;
    }
    // 只有订阅真的强制了模式才回写；否则会把用户之前选的模式覆盖成 original
    if (persist && _feedTranslateMode != null) _persistMode();
  }

  FetchPolicy get effectivePolicy => feedPolicyOverride ?? fetchPolicy;

  static String _snippetOf(List<Block> list) {
    for (final b in list) {
      if (!b.translatable) continue;
      final t = b.text
          .replaceAll(RegExp(r'\[\[\s*[DMF]\d+\s*\]\]'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (t.length >= 12) return t.length > 240 ? '${t.substring(0, 240)}…' : t;
    }
    return '';
  }

  /// 读当前正文来源的译文缓存（两套正文的段落可能对不上，不能互相顶）
  Map<int, String> _loadTranslations() =>
      db.translationsFor(article.id, targetLang, source: source);

  /// 把当前显示模式写进库：列表要按这个决定显示原文还是译文
  void _persistMode() {
    final value = switch (mode) {
      ReaderMode.original => 'original',
      ReaderMode.translated => 'translated',
      ReaderMode.bilingual => 'bilingual',
    };
    if (article.viewMode == value) return;
    db.setViewMode(article.id, value);
    article = article.copyWith(viewMode: value);
  }

  /// 把「当前正文第一段」的译文同步到列表摘要；没有译文就清空，别留别的来源的
  void _syncSnippetTranslation() {
    for (var i = 0; i < blocks.length; i++) {
      final tr = translations[i];
      if (tr != null && tr.isNotEmpty) {
        db.saveSnippetTranslation(article.id, tr);
        article = article.copyWith(snippetTr: tr);
        return;
      }
    }
    db.saveSnippetTranslation(article.id, '');
    article = article.copyWith(snippetTr: '');
  }

  /// 库里有标题译文但译文表里没这条时补上，保证阅读页和列表一致
  void _hydrateTitleTranslation() {
    if (translations.containsKey(-1)) return;
    final tr = article.titleTr;
    if (tr != null && tr.isNotEmpty) translations = {...translations, -1: tr};
  }

  // ------------------------------------------------------------------ AI 摘要

  /// 拼出喂给模型的正文：去掉代码块/图片/分割线，只留可读文字。
  String _summaryBody() {
    final buf = StringBuffer();
    for (final b in blocks) {
      if (b.kind == BlockKind.code ||
          b.kind == BlockKind.image ||
          b.kind == BlockKind.video ||
          b.kind == BlockKind.divider) {
        continue;
      }
      final t = b.text
          .replaceAll(RegExp(r'\[\[\s*[DMF]\d+\s*\]\]'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (t.isEmpty) continue;
      if (buf.isNotEmpty) buf.write('\n\n');
      buf.write(t);
    }
    var text = buf.toString().trim();
    if (text.isEmpty) {
      text = plainTextOf(article.contentHtml ?? article.summaryHtml ?? '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
    }
    if (text.length > 12000) text = '${text.substring(0, 12000)}…';
    return text;
  }

  String? _summaryCacheKey() {
    final s = summarizer;
    if (s == null) return null;
    final body = _summaryBody();
    if (body.isEmpty) return null;
    final digest = sha256
        .convert(utf8.encode('$targetLang|${s.model}|${s.summaryPrompt}|$body'))
        .toString()
        .substring(0, 16);
    return 'ai-sum:${article.id}:$digest';
  }

  /// 正文换了一套（或设置换了）就重新从缓存找摘要；找不到就空着等用户点。
  void _restoreSummary() {
    if (summarizing) return;
    final body = _summaryBody();
    if (body.isEmpty ||
        (summaryMinChars > 0 && body.runes.length < summaryMinChars)) {
      aiSummary = null;
      summaryError = null;
      return;
    }
    final key = _summaryCacheKey();
    if (key == null) {
      aiSummary = null;
      summaryError = null;
      return;
    }
    final cached = db.cached(key);
    aiSummary = (cached != null && cached.trim().isNotEmpty)
        ? cached.trim()
        : null;
    summaryError = null;
  }

  /// 自动摘要：开了设置且正文够长、没有缓存/错误时才调用。
  Future<void> autoSummarizeIfNeeded({required bool auto}) async {
    if (!auto || summarizing || aiSummary != null || summaryError != null) {
      return;
    }
    final body = _summaryBody();
    if (body.isEmpty) return;
    if (summaryMinChars > 0 && body.runes.length < summaryMinChars) return;
    await summarize(auto: true);
  }

  Future<void> summarize({bool force = false, bool auto = false}) async {
    if (summarizing) return;
    final s = summarizer;
    if (s == null) {
      if (auto) return;
      summaryError = 'AI 摘要服务未配置';
      _emit();
      return;
    }
    final body = _summaryBody();
    if (body.isEmpty) {
      if (auto) return;
      summaryError = '这篇没有可摘要的正文';
      _emit();
      return;
    }
    final chars = body.runes.length;
    if (summaryMinChars > 0 && chars < summaryMinChars) {
      if (auto) return;
      summaryError = '正文只有 $chars 字，少于 $summaryMinChars 字，不需要生成摘要';
      _emit();
      return;
    }
    final key = _summaryCacheKey();
    if (key == null) return;
    if (!force) {
      final cached = db.cached(key);
      if (cached != null && cached.trim().isNotEmpty) {
        aiSummary = cached.trim();
        summaryError = null;
        _emit();
        return;
      }
    }

    summarizing = true;
    summaryError = null;
    _emit();
    try {
      final out = await s.summarize(
        title: article.title,
        body: body,
        targetLang: targetLang,
      );
      if (_disposed) return;
      aiSummary = out.trim();
      db.setCached(key, aiSummary!);
    } catch (e) {
      if (!_disposed) {
        summaryError = e is TranslationException
            ? e.message
            : 'AI 摘要失败：$e';
      }
    } finally {
      if (!_disposed) {
        summarizing = false;
        _emit();
      }
    }
  }

  List<Block> _upgradeLegacyBlocks(
    int articleId,
    List<Block> list,
    ContentSource src,
  ) {
    if (list.isEmpty) return list;
    final upgrade = upgradeLegacyDetails(list);
    if (upgrade.changedIndexes.isEmpty) return list;
    final originalSource = article.contentSource;
    db.saveBlocks(articleId, upgrade.blocks, src);
    db.setContentSource(articleId, originalSource);
    if (upgrade.countChanged) {
      db.clearBlockTranslations(articleId, targetLang, source: src);
    } else {
      db.clearBlockTranslations(
        articleId,
        targetLang,
        source: src,
        indices: upgrade.changedIndexes,
      );
    }
    unawaited(Diag.log(
      '[migrate] id=$articleId source=${src.name} 升级 details 块 ${upgrade.changedIndexes.length} 个',
    ));
    return upgrade.blocks;
  }

  /// 从订阅自带的 contentHtml / summaryHtml 里切出正文块。
  ///
  /// [requireFull] 为 true 时沿用「总量够 80 字或有视频」的门槛，太短的摘要
  /// 不算正文（否则自动抓网页的逻辑会以为已经有内容了）；false 时放宽，
  /// 只要有一段文字就收，用来给「网页版 → 订阅版」兜底。
  List<Block> _feedBlocksFromHtml({required bool requireFull}) {
    final feedHtml = article.contentHtml ?? article.summaryHtml;
    if (feedHtml == null || feedHtml.trim().isEmpty) return const [];
    final ex = extractReadable(feedHtml, url: article.url);
    if (ex.blocks.isEmpty) return const [];
    if (!requireFull) return ex.blocks;
    final chars = ex.blocks.fold<int>(0, (n, b) => n + b.text.length);
    final hasVideo = ex.blocks.any((b) => b.kind == BlockKind.video);
    if (chars >= 80 || hasVideo) return ex.blocks;
    return const [];
  }

  Future<void> load() async {
    article = db.article(article.id) ?? article;
    unawaited(Diag.log(
      '[load] id=${article.id} viewMode=${article.viewMode} '
      'feed=${article.hasFeedBlocks}(${article.feedBlocksJson?.length}) '
      'web=${article.hasWebBlocks}(${article.webBlocksJson?.length}) '
      'content=${article.contentHtml?.length} summary=${article.summaryHtml?.length} '
      'sourceCol=${article.contentSource.name} policy=$fetchPolicy '
      'feedPolicy=${db.feed(article.feedId)?.fetchPolicy}',
    ));
    _applyFeedOverrides();
    // 恢复上次选的显示模式（订阅强制指定时不覆盖）
    if (_feedTranslateMode == null) {
      mode = switch (article.viewMode) {
        'translated' => ReaderMode.translated,
        'bilingual' => ReaderMode.bilingual,
        _ => ReaderMode.original,
      };
    }
    feedBlocks = article.blocksFor(ContentSource.feed);
    webBlocks = article.blocksFor(ContentSource.web);
    // 曾经只抓了网页版、订阅内容没存过块（比如订阅只给摘要），
    // 这里现从 contentHtml/summaryHtml 补一份，否则「网页 → 订阅」的
    // 切换入口会因为 feedBlocks 为空直接消失，回不去订阅版
    if (feedBlocks.isEmpty && article.hasWebBlocks) {
      feedBlocks = _feedBlocksFromHtml(requireFull: false);
    }
    source = article.effectiveSource;

    // 旧缓存里 details 可能被压进 <p>，就地升级成可折叠块
    feedBlocks = _upgradeLegacyBlocks(article.id, feedBlocks, ContentSource.feed);
    webBlocks = _upgradeLegacyBlocks(article.id, webBlocks, ContentSource.web);
    if (feedBlocks.isNotEmpty || webBlocks.isNotEmpty) {
      final fresh = db.article(article.id);
      if (fresh != null) article = fresh;
      source = article.effectiveSource;
    }

    if (blocks.isNotEmpty) {
      fromCache = true;
      translations = _loadTranslations();
      unawaited(Diag.log(
        '[load] 命中已有块：source=${source.name} blocks=${blocks.length} '
        'translations=${translations.length} lang=$targetLang',
      ));
      _hydrateTitleTranslation();
      // 老缓存没有摘要：补上，否则列表只能用 RSS summary，和正文对不上
      if (article.snippet == null || article.snippet!.isEmpty) {
        final snippet = _snippetOf(blocks);
        if (snippet.isNotEmpty) {
          db.setSnippet(article.id, snippet);
          article = article.copyWith(snippet: snippet);
        }
      }
      _syncSnippetTranslation();
      _restoreSummary();
      _emit();
      return;
    }

    // 还没切过块：先把 feed 内容切出来
    final feedIsFull = feedContentIsFullArticle(article.contentHtml, article.summaryHtml);
    if (feedBlocks.isEmpty) feedBlocks = _feedBlocksFromHtml(requireFull: true);
    _emit();

    final shouldFetch = switch (effectivePolicy) {
      FetchPolicy.never => false,
      FetchPolicy.always => true,
      // 智能：feed 已经是全文就不爬
      FetchPolicy.auto => !feedIsFull,
    };

    // 上次自动抓取失败过：不再自动重试，等用户自己点云朵按钮
    final autoFetchBlocked = article.fetchFailedAt != null;
    if (shouldFetch && autoFetchBlocked) {
      unawaited(Diag.log('[load] 自动抓取被标记为失败过，跳过（等手动）'));
      extractError = '上次没能抓到网页正文，点右上角的云朵可以重试';
      _restoreSummary();
      _emit();
    } else if (shouldFetch) {
      await extract(quiet: blocks.isNotEmpty);
      if (blocks.isEmpty && extractError == null) {
        extractError = '没能从页面里提取出正文';
      }
    } else {
      if (feedBlocks.isNotEmpty) {
        saveSource(ContentSource.feed, feedBlocks);
        source = ContentSource.feed;
      }
      translations = _loadTranslations();
      _hydrateTitleTranslation();
      if (blocks.isEmpty) {
        extractError = '这个订阅只提供了摘要，可以点右上角抓原文';
      }
      _restoreSummary();
      _emit();
    }
  }

  static int _textLength(List<Block> list) =>
      list.fold(0, (n, b) => n + b.text.length);

  void saveSource(ContentSource src, List<Block> list) {
    db.saveBlocks(article.id, list, src);
    article = article.copyWith(
      feedBlocksJson: src == ContentSource.feed ? Block.encodeList(list) : null,
      webBlocksJson: src == ContentSource.web ? Block.encodeList(list) : null,
      contentSource: src,
      fetchedAt: DateTime.now().millisecondsSinceEpoch,
    );
    onArticleUpdated?.call(article);
  }

  Future<void> extract({bool quiet = false}) async {
    final url = article.url;
    if (url == null || url.isEmpty) {
      if (!quiet) extractError = '这篇文章没有原文链接';
      _emit();
      return;
    }
    if (extracting) return;

    extracting = true;
    if (!quiet) extractError = null;
    _emit();

    var ok = false;
    try {
      final ex = await ArticleFetcher.fetchAndExtract(url, mode: proxyMode);
      ok = true;
      webBlocks = ex.blocks;
      unawaited(Diag.log('[extract] 抓到 ${webBlocks.length} 块，准备写库'));
      saveSource(ContentSource.web, webBlocks);

      // 有些站点的网页版更短（付费墙、懒加载、反爬），这时候别把好的订阅内容顶掉
      final webLen = _textLength(webBlocks);
      final feedLen = _textLength(feedBlocks);
      if (feedLen > 0 && webLen < feedLen * 0.8) {
        source = ContentSource.feed;
        notice = '网页版比订阅内容更短，已保留订阅版';
      } else {
        source = ContentSource.web;
        notice = null;
      }
      db.setContentSource(article.id, source);
      translations = _loadTranslations();
      extractError = null;
    } on FetchException catch (e) {
      unawaited(Diag.log('[extract] 失败：${e.message}'));
      if (!quiet) {
        extractError = e.message;
        extractFailure = e.failure;
      }
    } catch (e) {
      if (!quiet) extractError = '$e';
    } finally {
      extracting = false;
      // 抓取成功就清掉失败标记；失败过就别在下次打开时自动重试
      db.setFetchFailed(article.id, failed: !ok);
      article = db.article(article.id) ?? article;
      _restoreSummary();
      _emit();
    }
  }

  /// 清掉已抓取的网页正文，回到订阅版（订阅块也没有时再从摘要补一份）
  void clearWeb() {
    if (webBlocks.isEmpty) return;
    webBlocks = const [];
    db.clearWebBlocks(article.id);
    if (feedBlocks.isEmpty) feedBlocks = _feedBlocksFromHtml(requireFull: false);
    article = db.article(article.id) ?? article;
    source = article.effectiveSource;
    translations = _loadTranslations();
    _syncSnippetTranslation();
    _hydrateTitleTranslation();
    _restoreSummary();
    _emit();
    onArticleUpdated?.call(article);
  }

  /// 在「订阅原文」和「网页抓取」之间切换。网页版还没抓过就顺手抓一次。
  Future<void> switchSource(ContentSource next) async {
    if (next == source) return;
    if (next == ContentSource.web && webBlocks.isEmpty) {
      await extract();
      return;
    }
    if (next == ContentSource.feed && feedBlocks.isEmpty) {
      feedBlocks = _feedBlocksFromHtml(requireFull: false);
      if (feedBlocks.isEmpty) return;
    }

    source = next;
    // 重存一次同一套块：顺带把列表摘要刷成这一套正文的第一段
    db.saveBlocks(article.id, blocks, next);
    db.setContentSource(article.id, next);
    article = article.copyWith(contentSource: next);
    translations = _loadTranslations();
    _syncSnippetTranslation();
    _hydrateTitleTranslation();
    _restoreSummary();
    _emit();
    // 列表摘要/标题都变了，得让外面重查一次
    onArticleUpdated?.call(article);
  }

  // ------------------------------------------------------------------ 翻译

  void setMode(ReaderMode m) {
    mode = m;
    _persistMode();
    _emit();
    // 列表按 view_mode 渲染，切了模式必须让外面重查一次
    onArticleUpdated?.call(article);
    // 即使正文命中缓存也要跑一次，好把标题补上
    if (m != ReaderMode.original && !translating && !translations.containsKey(-1)) {
      unawaited(translate());
    }
  }

  Future<void> _translateTitle({bool force = false}) async {
    final cached = db.translationsFor(article.id, targetLang, source: source)[-1];
    if (cached != null && !force) {
      translations = {...translations, -1: cached};
      return;
    }
    final title = article.title.trim();
    if (title.isEmpty) return;
    try {
      final out = await service.translateOne(title, target: targetLang);
      db.saveTranslation(article.id, -1, targetLang, 'title', out, source: source);
      db.saveTitleTranslation(article.id, out); // 列表要能查到
      article = article.copyWith(titleTr: out);
      translations = {...translations, -1: out};
      _emit();
    } catch (_) {}
  }

  /// 打开文章后要不要自动开始翻译。
  ///
  /// 只要当前就是「译文」或「双语」，不管全局的「自动翻译」开关，都应该翻——
  /// 否则会停在一堆没译文的原文上，看着像坏了。
  Future<void> autoTranslateIfNeeded({required bool globalAuto}) async {
    if (!autoTranslateAllowed) return;      // 订阅设了「不自动翻译」
    if (hasTranslation) return;             // 已经翻过
    final wantsTranslation = mode != ReaderMode.original;
    if (!globalAuto && !wantsTranslation) return;
    await translate();
  }

  /// 缓存里是不是已经把这篇正文都翻完了（已是目标语言的段落不算缺）
  Map<int, String> _missingFromCache() {
    final cached = _loadTranslations();
    final missing = <int, String>{};
    for (var i = 0; i < blocks.length; i++) {
      final b = blocks[i];
      if (!b.translatable) continue;
      if (TranslationService.isTargetLanguage(b.text, targetLang)) continue;
      if (!cached.containsKey(i)) missing[i] = '';
    }
    return missing;
  }

  Future<void> translate({bool force = false}) async {
    if (translating || blocks.isEmpty) return;

    // 全都在缓存里：直接把结果摆上去，不走「正在翻译」那一套，
    // 免得每次打开都闪一遍进度条，看着像重新翻了一遍
    if (!force && _missingFromCache().isEmpty) {
      final cached = _loadTranslations();
      if (cached.isNotEmpty) {
        translations = {...translations, ...cached};
        _translatedOnce = true;
        _emit();
        if (mode == ReaderMode.original) {
          mode = bilingualPreferred ? ReaderMode.bilingual : ReaderMode.translated;
          _persistMode();
          onArticleUpdated?.call(article);
          _emit();
        }
        return;
      }
    }

    final cachedCount = _loadTranslations().length;
    unawaited(Diag.log(
      '[translate] id=${article.id} source=${source.name} '
      'blocks=${blocks.length} translatable=${blocks.where((b) => b.translatable).length} '
      'cached=$cachedCount lang=$targetLang',
    ));
    translating = true;
    translateError = null;
    progress = TranslationProgress(done: 0, total: blocks.where((b) => b.translatable).length);
    _emit();

    final src = source;
    try {
      final result = await service.translateBlocks(
        articleId: article.id,
        blocks: blocks,
        target: targetLang,
        force: force,
        loadCache: () async => _loadTranslations(),
        saveCache: (i, hash, text) => Future.sync(
          () => db.saveTranslation(article.id, i, targetLang, hash, text, source: src),
        ),
        onBlock: (i, text) {
          translations = {...translations, i: text};
          _emit();
        },
        onProgress: (done, total) {
          progress = TranslationProgress(done: done, total: total);
          _emit();
        },
        isCancelled: () => _disposed,
      );
      translations = {...translations, ...result};
      await _translateTitle(force: force);

      // 列表摘要也跟着正文走
      _syncSnippetTranslation();
      onArticleUpdated?.call(article);
      _translatedOnce = true;
      if (result.isEmpty && !hasTranslation) {
        translateError = '这段内容已经是目标语言，或者没有可翻译的段落';
      }
    } on TranslationException catch (e) {
      translateError = e.message;
    } catch (e) {
      translateError = '翻译失败：$e';
    } finally {
      translating = false;
      progress = const TranslationProgress();
      _emit();
      // 用户点了翻译但还停在原文：按他设的显示方式切过去，别擅自选双语
      if (_translatedOnce && mode == ReaderMode.original && hasTranslation) {
        mode = bilingualPreferred ? ReaderMode.bilingual : ReaderMode.translated;
        _persistMode();
        _emit();
        onArticleUpdated?.call(article);
      }
    }
  }

  // ------------------------------------------------------------------ 其它

  void toggleStar() {
    article = article.copyWith(starred: !article.starred);
    db.setStarred(article.id, article.starred);
    onArticleUpdated?.call(article);
    _emit();
  }

  void markRead(bool read) {
    article = article.copyWith(read: read);
    db.markRead(article.id, read);
    onArticleUpdated?.call(article);
    _emit();
  }

}
