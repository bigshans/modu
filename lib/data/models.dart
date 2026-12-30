import 'dart:convert';

/// 文章正文被切成「块」。分块是双语对照和增量翻译的基础：
/// 翻译以块为单位缓存，改版式或换引擎都不会污染已有结果。
enum BlockKind { paragraph, heading, quote, code, list, image, video, divider, table, details }

class Block {
  const Block({required this.kind, required this.html, this.text = ''});

  final BlockKind kind;

  /// 原始 HTML（图片、代码块等原样保留）
  final String html;

  /// 纯文本，用于翻译与检索；图片/分割线为空
  final String text;

  /// 代码、图片、表格、分割线永远不翻——翻了就是破坏
  bool get translatable =>
      text.trim().isNotEmpty &&
      kind != BlockKind.code &&
      kind != BlockKind.image &&
      kind != BlockKind.video &&
      kind != BlockKind.table &&
      kind != BlockKind.divider;

  Map<String, dynamic> toJson() => {'k': kind.name, 'h': html, 't': text};

  factory Block.fromJson(Map<String, dynamic> j) => Block(
    kind: BlockKind.values.asNameMap()[j['k']] ?? BlockKind.paragraph,
    html: (j['h'] ?? '') as String,
    text: (j['t'] ?? '') as String,
  );

  static String encodeList(List<Block> blocks) =>
      jsonEncode(blocks.map((b) => b.toJson()).toList(growable: false));

  static List<Block> decodeList(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final list = jsonDecode(raw) as List;
      return list
          .map((e) => Block.fromJson(e as Map<String, dynamic>))
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }
}

class Feed {
  const Feed({
    required this.id,
    required this.url,
    required this.title,
    required this.addedAt,
    this.siteUrl,
    this.iconUrl,
    this.folder,
    this.lastFetchedAt,
    this.lastError,
    this.proxyMode = 'auto',
    this.fetchPolicy = 'auto',
    this.refreshInterval,
    this.translateLang,
    this.translateMode = 'auto',
    this.rsshubBase,
    this.updatedAt,
    this.unread = 0,
    this.total = 0,
  });

  final int id;
  final String url;
  final String title;
  final String? siteUrl;
  final String? iconUrl;
  final String? folder;
  final int addedAt;
  final int? lastFetchedAt;
  final String? lastError;

  /// 代理策略：auto（跟随全局并自动换路）/ proxy（强制走代理）/ direct（强制直连）
  final String proxyMode;

  /// 正文抓取策略：auto（跟随全局设置）/ always / never
  final String fetchPolicy;

  /// 单独设定的更新间隔（分钟）。null = 跟随全局；0 = 只手动
  final int? refreshInterval;

  /// 翻译目标语言。null = 跟随全局
  final String? translateLang;

  /// 翻译显示方式：auto（跟随全局）/ bilingual / translated / off（不自动翻译）
  final String translateMode;

  /// RSSHub 订阅记下自己用的实例；null = 普通订阅。
  /// 有了它，换实例时才能「路由不动、只换 base」。
  final String? rsshubBase;

  /// 标题 / 文件夹 / 地址最后一次改动的时刻（毫秒）。同步时比大小用。
  final int? updatedAt;

  final int unread;
  final int total;

  factory Feed.fromRow(Map<String, Object?> r) => Feed(
    id: r['id'] as int,
    url: r['url'] as String,
    title: r['title'] as String,
    siteUrl: r['site_url'] as String?,
    iconUrl: r['icon_url'] as String?,
    folder: r['folder'] as String?,
    addedAt: r['added_at'] as int,
    lastFetchedAt: r['last_fetched_at'] as int?,
    lastError: r['last_error'] as String?,
    proxyMode: (r['proxy_mode'] as String?) ?? 'auto',
    fetchPolicy: (r['fetch_policy'] as String?) ?? 'auto',
    refreshInterval: r['refresh_interval'] as int?,
    translateLang: r['translate_lang'] as String?,
    translateMode: (r['translate_mode'] as String?) ?? 'auto',
    rsshubBase: r['rsshub_base'] as String?,
    updatedAt: r['updated_at'] as int?,
    unread: (r['unread'] as int?) ?? 0,
    total: (r['total'] as int?) ?? 0,
  );
}

/// 单个订阅的可选项：更新频率 / 翻译 / 正文抓取 / 代理 / RSSHub 实例。
/// 新增和编辑订阅共用同一份，避免两个弹窗的设置虎头蛇尾对不上。
class FeedOptions {
  const FeedOptions({
    this.proxyMode = 'auto',
    this.fetchPolicy = 'auto',
    this.refreshInterval,
    this.translateLang,
    this.translateMode = 'auto',
    this.rsshubBase,
  });

  /// auto / proxy / direct（见 Net 的 ProxyMode）
  final String proxyMode;

  /// auto / always / never
  final String fetchPolicy;

  /// 分钟；null = 跟随全局，0 = 只手动
  final int? refreshInterval;

  /// 目标语言；null = 跟随全局
  final String? translateLang;

  /// auto / bilingual / translated / off
  final String translateMode;

  /// RSSHub 订阅用的实例；普通订阅为 null
  final String? rsshubBase;

  static const _unset = Object();

  factory FeedOptions.fromFeed(Feed f) => FeedOptions(
    proxyMode: f.proxyMode,
    fetchPolicy: f.fetchPolicy,
    refreshInterval: f.refreshInterval,
    translateLang: f.translateLang,
    translateMode: f.translateMode,
    rsshubBase: f.rsshubBase,
  );

  /// 只看用户可选的偏好，不管 RSSHub 实例（那是订阅自身类型决定的）
  bool get isDefault =>
      proxyMode == 'auto' &&
      fetchPolicy == 'auto' &&
      refreshInterval == null &&
      translateLang == null &&
      translateMode == 'auto';

  FeedOptions copyWith({
    String? proxyMode,
    String? fetchPolicy,
    Object? refreshInterval = _unset,
    Object? translateLang = _unset,
    String? translateMode,
    Object? rsshubBase = _unset,
  }) => FeedOptions(
    proxyMode: proxyMode ?? this.proxyMode,
    fetchPolicy: fetchPolicy ?? this.fetchPolicy,
    refreshInterval: identical(refreshInterval, _unset)
        ? this.refreshInterval
        : refreshInterval as int?,
    translateLang: identical(translateLang, _unset)
        ? this.translateLang
        : translateLang as String?,
    translateMode: translateMode ?? this.translateMode,
    rsshubBase: identical(rsshubBase, _unset)
        ? this.rsshubBase
        : rsshubBase as String?,
  );
}

/// 正文来源：订阅源自带的，还是从原网页抓的
enum ContentSource { feed, web }

class Article {
  const Article({
    required this.id,
    required this.feedId,
    required this.guid,
    required this.title,
    required this.createdAt,
    required this.read,
    required this.starred,
    this.url,
    this.author,
    this.summaryHtml,
    this.contentHtml,
    this.viewMode = 'original',
    this.titleTr,
    this.snippet,
    this.snippetTr,
    this.feedBlocksJson,
    this.webBlocksJson,
    this.contentSource = ContentSource.feed,
    this.publishedAt,
    this.wordCount = 0,
    this.fetchedAt,
    this.fetchFailedAt,
    this.feedTitle = '',
    this.feedTranslateMode = 'auto',
  });

  final int id;
  final int feedId;
  final String guid;
  final String title;
  final String? url;
  final String? author;
  final String? summaryHtml;

  /// feed 自带的正文（有的话可以离线阅读/抓取失败时兜底）
  final String? contentHtml;

  /// 阅读页当前选中的显示模式：original / translated / bilingual
  final String viewMode;

  /// 标题译文（列表直接用）
  final String? titleTr;

  /// 列表摘要：取当前正文的第一段，比 RSS 原始 summary 更贴合阅读页
  final String? snippet;

  /// 摘要的译文
  final String? snippetTr;

  /// 从订阅源内容切出来的块
  final String? feedBlocksJson;

  /// 从原网页抓下来切出来的块
  final String? webBlocksJson;

  /// 当前显示哪一套
  final ContentSource contentSource;

  final int? publishedAt;
  final int createdAt;
  final int? fetchedAt;

  /// 自动抓正文失败过的时间戳：有值就不再自动重试，等用户手动点
  final int? fetchFailedAt;
  final int wordCount;
  final bool read;
  final bool starred;
  final String feedTitle;

  /// 所属订阅的翻译显示方式，列表据此决定要不要展示译文
  final String feedTranslateMode;

  bool get hasFeedBlocks => feedBlocksJson != null && feedBlocksJson!.isNotEmpty;
  bool get hasWebBlocks => webBlocksJson != null && webBlocksJson!.isNotEmpty;

  /// 两套都有时，才能在「订阅原文 / 网页抓取」之间切换
  bool get canSwitchSource => hasFeedBlocks && hasWebBlocks;

  /// 列表排序用：没有发布时间的用抓取时间兜底
  int get sortKey => publishedAt ?? createdAt;

  DateTime get published => DateTime.fromMillisecondsSinceEpoch(sortKey);

  List<Block> blocksFor(ContentSource source) =>
      Block.decodeList(source == ContentSource.web ? webBlocksJson : feedBlocksJson);

  /// 优先网页版（更干净），没有再退回订阅内容
  ContentSource get effectiveSource {
    if (contentSource == ContentSource.web && hasWebBlocks) return ContentSource.web;
    if (contentSource == ContentSource.feed && hasFeedBlocks) return ContentSource.feed;
    if (hasWebBlocks) return ContentSource.web;
    if (hasFeedBlocks) return ContentSource.feed;
    return ContentSource.feed;
  }

  List<Block> get blocks => blocksFor(effectiveSource);

  factory Article.fromRow(Map<String, Object?> r) => Article(
    id: r['id'] as int,
    feedId: r['feed_id'] as int,
    guid: r['guid'] as String,
    title: (r['title'] as String?) ?? '',
    url: r['url'] as String?,
    author: r['author'] as String?,
    summaryHtml: r['summary_html'] as String?,
    contentHtml: r['content_html'] as String?,
    viewMode: (r['view_mode'] as String?) ?? 'original',
    titleTr: r['title_tr'] as String?,
    snippet: r['snippet'] as String?,
    snippetTr: r['snippet_tr'] as String?,
    feedBlocksJson: r['feed_blocks_json'] as String?,
    webBlocksJson: r['web_blocks_json'] as String?,
    contentSource: (r['content_source'] as String?) == 'web'
        ? ContentSource.web
        : ContentSource.feed,
    publishedAt: r['published_at'] as int?,
    createdAt: r['created_at'] as int,
    fetchedAt: r['fetched_at'] as int?,
    fetchFailedAt: r['fetch_failed_at'] as int?,
    wordCount: (r['word_count'] as int?) ?? 0,
    read: (r['read'] as int? ?? 0) != 0,
    starred: (r['starred'] as int? ?? 0) != 0,
    feedTitle: (r['feed_title'] as String?) ?? '',
    feedTranslateMode: (r['feed_translate_mode'] as String?) ?? 'auto',
  );

  /// 列表里显示的标题：只有这篇当前处于译文/双语模式才用译文
  String get displayTitle =>
      (viewMode != 'original' && titleTr != null && titleTr!.isNotEmpty) ? titleTr! : title;

  Article copyWith({
    bool? read,
    bool? starred,
    String? viewMode,
    String? titleTr,
    String? snippet,
    String? snippetTr,
    String? feedBlocksJson,
    String? webBlocksJson,
    ContentSource? contentSource,
    int? wordCount,
    int? fetchedAt,
    bool clearFetchFailed = false,
  }) => Article(
    id: id,
    feedId: feedId,
    guid: guid,
    title: title,
    url: url,
    author: author,
    summaryHtml: summaryHtml,
    contentHtml: contentHtml,
    viewMode: viewMode ?? this.viewMode,
    titleTr: titleTr ?? this.titleTr,
    snippet: snippet ?? this.snippet,
    snippetTr: snippetTr ?? this.snippetTr,
    feedBlocksJson: feedBlocksJson ?? this.feedBlocksJson,
    webBlocksJson: webBlocksJson ?? this.webBlocksJson,
    contentSource: contentSource ?? this.contentSource,
    publishedAt: publishedAt,
    createdAt: createdAt,
    fetchedAt: fetchedAt ?? this.fetchedAt,
    fetchFailedAt: clearFetchFailed ? null : fetchFailedAt,
    wordCount: wordCount ?? this.wordCount,
    read: read ?? this.read,
    starred: starred ?? this.starred,
    feedTitle: feedTitle,
    feedTranslateMode: feedTranslateMode,
  );
}

/// 翻译结果的一行
class BlockTranslation {
  const BlockTranslation(this.blockIndex, this.text);
  final int blockIndex;
  final String text;
}
