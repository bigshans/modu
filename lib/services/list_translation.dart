import 'package:flutter/foundation.dart';

import '../data/db.dart';
import '../data/extractor.dart';
import '../data/models.dart';
import 'translation.dart';

/// 拉订阅之后，把「列表上看得到的字」先翻好：标题 + 摘要，不碰正文。
///
/// 顺序：**从新到旧**，且**标题优先**——先把这一批的标题全部翻出来（列表上
/// 最先被看到的字段），再回头补摘要。语言和引擎与阅读页的翻译设置完全一致
/// （订阅单独指定的语言优先），订阅设成「不自动翻译」就整条跳过。
///
/// 请求按语言分组后走 [TranslationService.translateSegments] 打包发送，
/// 同一批的标题（或摘要）合进一条请求，不再一篇一条。
class ListTranslator {
  ListTranslator({
    required this.db,
    required this.service,
    required this.settings,
    this.onTranslated,
    this.onError,
    Set<int>? inFlight,
  }) : _inFlight = inFlight ?? <int>{};

  final Db db;
  final TranslationService service;
  final TranslationSettings settings;

  /// 每翻好一段回调一次，外面拿去就地更新列表
  final void Function(Article article)? onTranslated;

  /// 整批出了问题（限流 / 网络不通）时报一次，免得界面看着像什么都没发生
  final void Function(String message)? onError;

  /// 正在翻的文章 id：刷新和「进列表补翻」可能同时启动，别重复请求。
  /// 由调用方传共享集合时，多个 [ListTranslator] 实例也能互相去重；
  /// 不传就自己管。
  final Set<int> _inFlight;

  /// 只翻这些文章（刚拉下来、还没有译文的那些）
  Future<void> translate(Iterable<int> ids) async {
    final claimed = <int>[];
    for (final id in ids) {
      if (_inFlight.add(id)) claimed.add(id);
    }
    if (claimed.isEmpty) return;
    try {
      await _translateClaimed(claimed);
    } finally {
      _inFlight.removeAll(claimed);
    }
  }

  Future<void> _translateClaimed(List<int> ids) async {
    final jobs = _collect(ids);

    // 排查用：为什么这篇没翻，日志里能看到是「没开自动翻译」还是「本来就是目标语言」
    if (jobs.length != ids.length) {
      debugPrint('[list-tr] 收到 ${ids.length} 篇，需要翻 ${jobs.length} 篇'
          '（自动翻译=${settings.autoTranslate}，双语=${settings.bilingual}，'
          '语言=${settings.targetLang}）');
    }
    if (jobs.isEmpty) return;

    // 按目标语言分组：同一批请求只能有一种目标语言
    final byLang = <String, List<int>>{};
    for (final e in jobs.entries) {
      byLang.putIfAbsent(e.value.lang, () => []).add(e.key);
    }
    // 新的在前：先翻刚拉下来、用户最可能看的那些
    for (final queue in byLang.values) {
      queue.sort((a, b) => jobs[b]!.sortKey.compareTo(jobs[a]!.sortKey));
    }

    var stopped = false;
    var reported = false;
    void report(Object e) {
      if (reported) return;
      reported = true;
      final message = e is TranslationException ? e.message : '$e';
      onError?.call(message.length > 120 ? '${message.substring(0, 120)}…' : message);
      if (e is RateLimitedException) stopped = true;
    }

    // 第一轮：只翻标题，翻好一篇列表上就有一篇是译文
    for (final entry in byLang.entries) {
      if (stopped) break;
      final lang = entry.key;
      final queue = entry.value;
      final texts = [for (final id in queue) jobs[id]!.article.title.trim()];
      await service.translateSegments(
        texts,
        target: lang,
        onSegment: (i, out) {
          final id = queue[i];
          final job = jobs[id]!;
          if (out.isEmpty) return;
          // 优先级：正文翻译 > 列表翻译。正文已经翻过就别用列表的结果覆盖它，
          // 迟到的列表翻译（先发后到）也不会把正文的译文顶掉。
          if (!db.saveTitleTranslationIfEmpty(id, out)) return;
          // 显示模式：用户/正文已经定了就保持原样，只补标题
          final wroteMode = db.setViewModeIfOriginal(id, job.mode);
          final currentMode = wroteMode ? job.mode : db.viewModeOf(id);
          final updated = job.article.copyWith(titleTr: out, viewMode: currentMode);
          job.article = updated;
          onTranslated?.call(updated);
        },
        onFailed: (_, error) => report(error),
      );
    }

    // 第二轮：再补摘要，不跟标题抢
    if (stopped) return;
    for (final entry in byLang.entries) {
      if (stopped) break;
      final lang = entry.key;
      final queue = <int>[];
      final snippets = <String>[];
      for (final id in entry.value) {
        final job = jobs[id]!;
        // 标题都没翻成，摘要就先算了
        if ((job.article.titleTr ?? '').isEmpty) continue;
        final snippet = _snippetOf(job.article);
        if (snippet.isEmpty) continue;
        queue.add(id);
        snippets.add(snippet);
      }
      if (queue.isEmpty) continue;
      await service.translateSegments(
        snippets,
        target: lang,
        onSegment: (i, out) {
          final id = queue[i];
          final job = jobs[id]!;
          if (out.isEmpty) return;
          if (!db.saveSnippetTranslationIfEmpty(id, out)) return;
          final updated = job.article.copyWith(snippetTr: out);
          job.article = updated;
          onTranslated?.call(updated);
        },
        onFailed: (_, error) => report(error),
      );
    }
  }

  /// 先筛一遍：谁能翻、翻成什么语言、翻完显示成什么模式。
  /// 判断规则和阅读页共用 [resolveTranslationPolicy]：
  /// 订阅设了不翻就不翻、订阅指定了模式就照它、跟随全局的才看全局开关。
  Map<int, _Job> _collect(Iterable<int> ids) {
    final feeds = {for (final f in db.feeds()) f.id: f};
    final articles = db.articlesByIds(ids);
    final jobs = <int, _Job>{};
    for (final id in ids) {
      final a = articles[id];
      if (a == null) continue;
      if ((a.titleTr ?? '').isNotEmpty) continue;
      final feed = feeds[a.feedId];
      if (feed == null) continue;

      final policy = resolveTranslationPolicy(
        feedMode: feed.translateMode,
        feedLang: feed.translateLang,
        settings: settings,
      );
      if (!policy.enabled) continue;
      if (TranslationService.isTargetLanguage(a.title, policy.lang)) continue;

      jobs[id] = _Job(policy.lang, policy.displayMode, a.sortKey, a);
    }
    return jobs;
  }

  /// 列表摘要优先用正文第一段（有的话），没有就用 RSS 给的摘要
  static String _snippetOf(Article a) {
    final snippet = (a.snippet ?? '').trim();
    final text = snippet.isNotEmpty ? snippet : plainTextOf(a.summaryHtml);
    if (text.length < 12) return '';
    return text.length > 240 ? '${text.substring(0, 240)}…' : text;
  }
}

class _Job {
  _Job(this.lang, this.mode, this.sortKey, this.article);

  final String lang;
  final String mode;

  /// 排序用：越新越靠前
  final int sortKey;

  /// 随翻译进度就地更新（标题译完后再补摘要时用得上）
  Article article;
}
