import 'dart:convert';

import '../data/db.dart';
import '../data/models.dart';
import 'opml.dart';

/// 局域网同步允许带的设置项（key 白名单）。
///
/// 不同步设备相关的路径/缓存：自定义字体路径、RSSHub 规则缓存、内容版本号等。
const lanSyncSettingKeys = <String>{
  'themeMode',
  'accentColor',
  'readerFont',
  'readerFontFamily',
  'readerFontScale',
  'readerWidth',
  'readerWidthAuto',
  'engine',
  'aiProvider',
  'targetLang',
  'bilingual',
  'translateStyle',
  'autoTranslate',
  'autoSummary',
  'aiFolderSuggest',
  'aiDigestAuto',
  'aiDigestBatchSize',
  'aiDigestFocus',
  'aiDigestPrompt',
  'summaryMinChars',
  'adBlock',
  'translatePrompt',
  'summaryPrompt',
  'openaiBase',
  'openaiKey',
  'openaiModel',
  'proxy',
  'fetchPolicy',
  'refreshInterval',
  'notifyUpdates',
  'autoReadOnView',
  'closeToTray',
  'rsshubInstances',
  'rsshubInstancesMine',
  'rsshubInstancesHidden',
  'rsshubInstance',
};

bool isLanSyncSettingKey(String key) =>
    lanSyncSettingKeys.contains(key) ||
    key.startsWith('aiKey_') ||
    key.startsWith('aiModel_') ||
    key.startsWith('aiBase_');

/// 从全部设置里拣出能同步的部分
Map<String, String> lanSyncableSettings(Map<String, String> all) => {
  for (final e in all.entries)
    if (isLanSyncSettingKey(e.key)) e.key: e.value,
};

/// 局域网同步的载荷：订阅清单 + 每个订阅下的文章和阅读状态 + 设置项。
///
/// 老版本只认 OPML，所以这里两种格式都要能来回：
/// - 新格式是本文件定义的 JSON（多带文章、已读、收藏）
/// - 收到 OPML 时就当成「只有订阅、没有文章」的清单
///
/// 只同步「文章本身 + 已读/收藏」，不同步译文：译文和语言、引擎绑定，
/// 换台设备重翻反而更靠谱。
class LanBundle {
  const LanBundle({required this.feeds, this.settings = const {}});

  final List<LanFeed> feeds;

  /// 可同步的设置项（见 [lanSyncableSettings]）
  final Map<String, String> settings;

  int get articleCount => feeds.fold(0, (n, f) => n + f.articles.length);

  static LanBundle empty() => const LanBundle(feeds: []);

  /// 从 OPML 条目构造（老版本发来的清单）
  factory LanBundle.fromEntries(List<OpmlEntry> entries) => LanBundle(
    feeds: [for (final e in entries) LanFeed(entry: e, articles: const [])],
  );

  /// 本机导出：每个订阅带上最近 [maxArticlesPerFeed] 篇
  static LanBundle fromDb(
    Db db, {
    int maxArticlesPerFeed = defaultArticlesPerFeed,
  }) {
    final feeds = <LanFeed>[];
    for (final f in db.feeds()) {
      final articles = db.articles(feedId: f.id, limit: maxArticlesPerFeed);
      feeds.add(
        LanFeed(
          entry: OpmlEntry(
            title: f.title,
            xmlUrl: f.url,
            siteUrl: f.siteUrl,
            folder: f.folder,
            updatedAt: f.updatedAt,
          ),
          articles: [for (final a in articles) LanArticle.fromArticle(a)],
        ),
      );
    }
    return LanBundle(
      feeds: feeds,
      settings: lanSyncableSettings(db.allSettings()),
    );
  }

  /// 单订阅最多带多少篇：整库一次性塞进内存会在手机上炸掉
  static const defaultArticlesPerFeed = 500;

  Map<String, dynamic> toJson() => {
    'modu': 1,
    'feeds': [for (final f in feeds) f.toJson()],
    if (settings.isNotEmpty) 'set': settings,
  };

  String encode() => jsonEncode(toJson());

  factory LanBundle.fromJson(Map<String, dynamic> j) {
    final raw = j['feeds'];
    final rawSettings = j['set'];
    final settings = <String, String>{};
    if (rawSettings is Map) {
      rawSettings.forEach((k, v) {
        final key = '$k';
        if (isLanSyncSettingKey(key) && v != null) settings[key] = '$v';
      });
    }
    if (raw is! List) return LanBundle(feeds: const [], settings: settings);
    return LanBundle(
      feeds: [
        for (final e in raw)
          if (e is Map) LanFeed.fromJson(Map<String, dynamic>.from(e)),
      ],
      settings: settings,
    );
  }

  static LanBundle decode(String raw) {
    final trimmed = raw.trimLeft();
    if (!trimmed.startsWith('{'))
      return LanBundle.fromEntries(parseOpml(raw).entries);
    final j = jsonDecode(raw);
    if (j is! Map) return LanBundle.empty();
    return LanBundle.fromJson(Map<String, dynamic>.from(j));
  }
}

/// 一个订阅 + 它的文章
class LanFeed {
  const LanFeed({required this.entry, required this.articles});

  final OpmlEntry entry;
  final List<LanArticle> articles;

  String get url => entry.xmlUrl;

  Map<String, dynamic> toJson() => {
    'url': entry.xmlUrl,
    'title': entry.title,
    if (entry.siteUrl != null) 'site': entry.siteUrl,
    if (entry.folder != null) 'folder': entry.folder,
    if (entry.updatedAt != null) 'at': entry.updatedAt,
    if (articles.isNotEmpty) 'articles': [for (final a in articles) a.toJson()],
  };

  factory LanFeed.fromJson(Map<String, dynamic> j) {
    final raw = j['articles'];
    return LanFeed(
      entry: OpmlEntry(
        title: (j['title'] ?? '') as String,
        xmlUrl: (j['url'] ?? '') as String,
        siteUrl: j['site'] as String?,
        folder: j['folder'] as String?,
        updatedAt: (j['at'] as num?)?.toInt(),
      ),
      articles: [
        if (raw is List)
          for (final e in raw)
            if (e is Map) LanArticle.fromJson(Map<String, dynamic>.from(e)),
      ],
    );
  }
}

/// 一篇文章的可同步字段。正文可能很大，字段名故意用短 key。
class LanArticle {
  const LanArticle({
    required this.guid,
    required this.title,
    this.url,
    this.author,
    this.publishedAt,
    this.createdAt,
    this.summaryHtml,
    this.contentHtml,
    this.feedBlocksJson,
    this.webBlocksJson,
    this.contentSource,
    this.viewMode,
    this.snippet,
    this.wordCount = 0,
    this.read = false,
    this.starred = false,
  });

  final String guid;
  final String title;
  final String? url;
  final String? author;
  final int? publishedAt;
  final int? createdAt;
  final String? summaryHtml;
  final String? contentHtml;
  final String? feedBlocksJson;
  final String? webBlocksJson;
  final String? contentSource;
  final String? viewMode;
  final String? snippet;
  final int wordCount;
  final bool read;
  final bool starred;

  factory LanArticle.fromArticle(Article a) => LanArticle(
    guid: a.guid,
    title: a.title,
    url: a.url,
    author: a.author,
    publishedAt: a.publishedAt,
    createdAt: a.createdAt,
    summaryHtml: a.summaryHtml,
    contentHtml: a.contentHtml,
    feedBlocksJson: a.feedBlocksJson,
    webBlocksJson: a.webBlocksJson,
    contentSource: a.contentSource.name,
    viewMode: a.viewMode,
    snippet: a.snippet,
    wordCount: a.wordCount,
    read: a.read,
    starred: a.starred,
  );

  Map<String, dynamic> toJson() => {
    'g': guid,
    't': title,
    if (url != null) 'u': url,
    if (author != null) 'a': author,
    if (publishedAt != null) 'p': publishedAt,
    if (createdAt != null) 'c': createdAt,
    if (summaryHtml != null) 's': summaryHtml,
    if (contentHtml != null) 'h': contentHtml,
    if (feedBlocksJson != null) 'fb': feedBlocksJson,
    if (webBlocksJson != null) 'wb': webBlocksJson,
    if (contentSource != null) 'cs': contentSource,
    if (viewMode != null) 'vm': viewMode,
    if (snippet != null) 'sn': snippet,
    if (wordCount > 0) 'w': wordCount,
    if (read) 'r': 1,
    if (starred) 'st': 1,
  };

  factory LanArticle.fromJson(Map<String, dynamic> j) => LanArticle(
    guid: (j['g'] ?? '') as String,
    title: (j['t'] ?? '') as String,
    url: j['u'] as String?,
    author: j['a'] as String?,
    publishedAt: (j['p'] as num?)?.toInt(),
    createdAt: (j['c'] as num?)?.toInt(),
    summaryHtml: j['s'] as String?,
    contentHtml: j['h'] as String?,
    feedBlocksJson: j['fb'] as String?,
    webBlocksJson: j['wb'] as String?,
    contentSource: j['cs'] as String?,
    viewMode: j['vm'] as String?,
    snippet: j['sn'] as String?,
    wordCount: (j['w'] as num?)?.toInt() ?? 0,
    read: (j['r'] as num?)?.toInt() == 1,
    starred: (j['st'] as num?)?.toInt() == 1,
  );
}

/// 内容同步页的结果：哪些订阅带正文、要不要合并收藏。
///
/// 正文逐源选；收藏是一个单独的开关（收藏的文章散在各个订阅里）。
class LanContentPick {
  const LanContentPick({required this.contentUrls, this.starred = true});

  /// 带正文的订阅地址（归一前的原始 xmlUrl）
  final Set<String> contentUrls;

  /// 合并收藏状态（只加不减）
  final bool starred;
}

/// 导入结果：订阅和文章分开计数
class LanImportResult {
  const LanImportResult({
    required this.feeds,
    this.articlesAdded = 0,
    this.articlesUpdated = 0,
  });

  final ImportResult feeds;
  final int articlesAdded;
  final int articlesUpdated;

  bool get isEmpty =>
      feeds.added == 0 &&
      feeds.updated == 0 &&
      articlesAdded == 0 &&
      articlesUpdated == 0;
}
