import 'dart:async';

import '../services/diag.dart';
import '../services/net.dart';
import '../services/rsshub.dart';
import '../services/rsshub_rules.dart';
import '../services/pow.dart';
import 'db.dart';
import 'feed_parser.dart';
import 'models.dart';

class FeedRefreshResult {
  FeedRefreshResult({
    required this.feedId,
    required this.added,
    this.addedIds = const [],
    this.error,
  });
  final int feedId;
  final int added;

  /// 这一轮新进来的文章 id，拉完顺手翻译列表用
  final List<int> addedIds;
  final String? error;
  bool get ok => error == null;
}

/// 站点里找到的一个可用订阅源
class FeedCandidate {
  const FeedCandidate({
    required this.url,
    required this.title,
    this.label,
    this.sourceLabel,
    this.siteUrl,
    this.itemCount = 0,
    this.latest,
    this.viaRssHub = false,
  });

  final String url;
  final String title;

  /// 区分同一站点多个源的标注：<link title="评论">、平台名等
  final String? label;

  /// 来源：页面声明 / 平台规则 / 常见地址 / RSSHub
  final String? sourceLabel;
  final String? siteUrl;
  final int itemCount;
  final DateTime? latest;

  /// 这条不是站点自己声明的订阅源，而是按 RSSHub 的站点规则匹配出来的
  final bool viaRssHub;

  String get host => Uri.tryParse(url)?.host ?? url;
}

/// 添加前先看一眼订阅信息（给 AI 分类建议用），不写库。
class FeedPreview {
  const FeedPreview({
    required this.title,
    required this.url,
    this.siteUrl,
    this.articleTitles = const [],
  });
  final String title;
  final String url;
  final String? siteUrl;
  final List<String> articleTitles;
}

/// 从页面里找到的一个候选订阅地址（带来源标注，方便区分多个源）
class DiscoveredFeed {
  const DiscoveredFeed({required this.url, this.label, required this.source});
  final String url;
  final String? label;

  /// 页面声明 / 平台规则 / 常见地址
  final String source;
}

class FeedService {
  FeedService(
    this.db, {
    this.rsshubInstances = const [],
    this.rsshubInstance,
    this.rssHubTimeout = const Duration(seconds: 6),
  });

  final Db db;

  /// 配置过的 RSSHub 实例（候选清单）
  final List<String> rsshubInstances;

  /// 当前选中的实例（可能为 null：没选过）
  final String? rsshubInstance;

  /// RSSHub 请求的硬超时。实例挂了就是挂了，宁可先记个错误也别把人卡住。
  final Duration rssHubTimeout;

  /// 真正在用的实例：同一时刻只用一个，所以这不是「优先级列表」
  String? get activeInstance =>
      rsshubInstance ?? (rsshubInstances.isEmpty ? null : rsshubInstances.first);

  /// 加订阅。只认真正的订阅地址 / RSSHub 路由，不自动探测站点首页。
  ///
  /// 要站点首页里找订阅源，走 [findFeeds]（界面上的「查找订阅源」按钮）。
  Future<Feed> add(
    String rawUrl, {
    String? folder,
    void Function(int id)? onInserted,
    FeedOptions options = const FeedOptions(),
  }) async {
    final hub = RssHub.parse(rawUrl, rsshubInstances);
    if (hub != null) {
      return _addRssHub(hub.route, folder: folder, options: options);
    }
    final url = _normalize(rawUrl);
    final existing = db.feedByUrl(url);
    if (existing != null) return existing;

    final (body, finalUrl) = await _get(url);

    ParsedFeed parsed;
    var finalFeedUrl = finalUrl;
    try {
      parsed = parseFeed(body, finalUrl);
    } on FeedFormatException {
      if (looksLikeBotChallenge(body)) {
        throw FeedFormatException('站点要求人机验证，请在浏览器里打开一次这个站点再试');
      }
      if (looksLikeHtml(body)) {
        throw FeedFormatException(
          '这个地址返回的是网页，不是订阅源；如果是站点首页，点「查找订阅源」手动找',
        );
      }
      rethrow;
    }

    final icon = parsed.iconUrl ?? _guessIcon(parsed.siteUrl);
    final id = db.addFeed(
      url: finalFeedUrl,
      title: parsed.title,
      siteUrl: parsed.siteUrl ?? _originOf(finalFeedUrl),
      iconUrl: icon,
      folder: folder,
      proxyMode: options.proxyMode,
      fetchPolicy: options.fetchPolicy,
      refreshInterval: options.refreshInterval,
      translateLang: options.translateLang,
      translateMode: options.translateMode,
    );
    db.updateFeedFetch(id, title: parsed.title, siteUrl: parsed.siteUrl, iconUrl: icon);
    db.insertArticles(id, parsed.items, now: _now, onInserted: onInserted);
    return db.feed(id)!;
  }

  /// 只读取订阅信息，不写库。用于在添加前拿标题/站点/最近文章让 AI 建议分类。
  Future<FeedPreview> previewFeed(String rawUrl) async {
    final hub = RssHub.parse(rawUrl, rsshubInstances);
    if (hub != null) {
      final base = activeInstance;
      final url = base == null ? rawUrl : RssHub.join(base, hub.route);
      return FeedPreview(
        title: _titleFromRoute(hub.route),
        url: url,
        siteUrl: _originOf(url),
      );
    }
    final url = _normalize(rawUrl);
    final (body, finalUrl) = await _get(url);
    final parsed = parseFeed(body, finalUrl);
    return FeedPreview(
      title: parsed.title,
      url: finalUrl,
      siteUrl: parsed.siteUrl,
      articleTitles: [for (final i in parsed.items.take(5)) i.title],
    );
  }

  Future<Feed> _addRssHub(
    String route, {
    String? folder,
    FeedOptions options = const FeedOptions(),
  }) async {
    final base = options.rsshubBase ?? activeInstance;
    if (base == null) {
      throw FeedFormatException(
        '这是 RSSHub 路由，先去 设置 → RSSHub 选一个实例（默认是 ${RssHub.official}）',
      );
    }

    // 同一个路由已经订过：直接把它挪到当前实例上用，不重复建订阅
    for (final f in db.feeds()) {
      if (f.rsshubBase == null) continue;
      if (RssHub.routeOfFeedUrl(f.url, f.rsshubBase) != route) continue;
      if (f.rsshubBase != base) {
        db.updateFeedRssHubBase(f.id, url: RssHub.join(base, route), base: base);
        return db.feed(f.id) ?? f;
      }
      return f;
    }

    final url = RssHub.join(base, route);

    // 添加就是添加：不等网络。标题先用路由凑，内容由界面层在后台刷新补上。
    // 实例挂了也不会卡住，错误等后台刷新时记到 feeds.last_error。
    final id = db.addFeed(
      url: url,
      title: _titleFromRoute(route),
      siteUrl: _originOf(url),
      iconUrl: _guessIcon(_originOf(url)),
      folder: folder,
      rsshubBase: base,
      proxyMode: options.proxyMode,
      fetchPolicy: options.fetchPolicy,
      refreshInterval: options.refreshInterval,
      translateLang: options.translateLang,
      translateMode: options.translateMode,
    );
    return db.feed(id)!;
  }

  /// 拉不到内容时给订阅凑个名字：`bilibili/user/dynamic/123` → `dynamic 123`
  static String _titleFromRoute(String route) {
    final parts = route.split('/').where((s) => s.isNotEmpty).toList();
    if (parts.isEmpty) return route.isEmpty ? 'RSSHub' : route;
    final last = parts.last;
    final isNumber = RegExp(r'^\d+$').hasMatch(last);
    if (isNumber && parts.length >= 2) return '${parts[parts.length - 2]} $last';
    return last;
  }

  Future<FeedRefreshResult> refresh(Feed feed) async {
    try {
      // 老订阅可能是在 RSSHub 支持之前加的：地址就在当前/已知实例下，就地认领
      final feed1 = _adopt(feed);
      // RSSHub 订阅只认选中的那个实例：不换路、不重试，超时就报错。
      // 实例多的是，卡在一个不响应的上面最难受。
      final viaHub = feed1.rsshubBase != null;
      final (body, finalUrl) = await _get(
        feed1.url,
        mode: ProxyMode.fromName(feed1.proxyMode),
        timeout: viaHub ? rssHubTimeout : const Duration(seconds: 25),
        maxAttempts: viaHub ? 1 : null,
      );
      final parsed = parseFeed(body, finalUrl);
      final addedIds = <int>[];
      final added = db.insertArticles(
        feed.id,
        parsed.items,
        now: _now,
        onInserted: addedIds.add,
      );
      db.updateFeedFetch(
        feed.id,
        title: parsed.title,
        siteUrl: parsed.siteUrl,
        iconUrl: parsed.iconUrl ?? _guessIcon(parsed.siteUrl) ?? feed.iconUrl,
        error: null,
      );
      return FeedRefreshResult(feedId: feed.id, added: added, addedIds: addedIds);
    } catch (e) {
      db.updateFeedFetch(feed.id, error: e.toString());
      rethrow;
    }
  }

  /// 给一个网站，找出它有哪些可用的订阅源。
  ///
  /// 顺序：站点自己声明的 <link rel=alternate> → 平台固定地址（YouTube 频道等）
  /// → 常见路径（/feed、/rss…）。每个候选都真的请求并解析一遍，只有能解析出
  /// 文章列表的才算数——这样用户看到的就是「能用」而不是「可能存在」。
  Future<List<FeedCandidate>> findFeeds(String rawUrl, {int limit = 12}) async {
    final hub = RssHub.parse(rawUrl, rsshubInstances);
    if (hub != null) return _rssHubCandidate(hub.route);
    final url = _normalize(rawUrl);

    // 页面本身就打不开也不耽误给建议：RSSHub 的规则只看地址
    final String body;
    final String finalUrl;
    try {
      final (b, u) = await _get(url);
      body = b;
      finalUrl = u;
    } catch (e) {
      final fromHub = await _rssHubSiteCandidates(url);
      if (fromHub.isNotEmpty) return fromHub;
      rethrow;
    }

    // 本身就是订阅地址
    if (!looksLikeHtml(body)) {
      final parsed = parseFeed(body, finalUrl);
      return [_candidateOf(finalUrl, parsed)];
    }

    final seeds = <DiscoveredFeed>[];
    final seenSeed = <String>{};
    void addSeed(DiscoveredFeed f) {
      if (f.url.isEmpty) return;
      final key = _seedKey(f.url);
      if (!seenSeed.add(key)) return;
      seeds.add(f);
    }

    // 先页面上自己声明的源（带 title 的能区分「文章 / 评论」），再平台规则，最后才是常见地址
    for (final f in discoverFeedLinks(body, finalUrl)) {
      if (f.source == '页面声明') addSeed(f);
    }
    final platform = platformFeedUrls(finalUrl, html: body);
    for (final u in platform) {
      addSeed(DiscoveredFeed(url: u, label: _platformLabel(finalUrl), source: '平台规则'));
    }
    for (final f in discoverFeedLinks(body, finalUrl)) {
      if (f.source == '常见地址') addSeed(f);
    }
    if (seeds.length > limit) seeds.removeRange(limit, seeds.length);

    final found = <int, FeedCandidate>{};
    Object? firstError;
    var next = 0;
    Future<void> worker() async {
      while (true) {
        final i = next++;
        if (i >= seeds.length) return;
        try {
          final (b, u) = await _get(seeds[i].url);
          found[i] = _candidateOf(u, parseFeed(b, u), seed: seeds[i]);
        } catch (e) {
          // 这个候选不通就算了，其它继续；记下第一个错误好告诉用户为什么
          firstError ??= e;
        }
      }
    }

    await Future.wait(List.generate(4, (_) => worker()));
    final native = <FeedCandidate>[];
    final seenUrl = <String>{};
    for (var i = 0; i < seeds.length; i++) {
      final c = found[i];
      if (c == null) continue;
      if (!seenUrl.add(_seedKey(c.url))) continue;
      native.add(c);
    }
    // 站点自己没发订阅源时，再看看 RSSHub 的站点规则能给它变出什么
    final fromHub = await _rssHubSiteCandidates(finalUrl);
    if (native.isEmpty && fromHub.isEmpty && firstError != null) {
      throw FeedFormatException(
        '没找到可用的订阅源：${firstError.toString().replaceFirst('FeedFormatException: ', '')}',
      );
    }
    return [...native, ...fromHub];
  }

  /// 按 RSSHub Radar 的站点规则匹配：给一个网页地址，列出「这站点能订什么」。
  ///
  /// 这里**不去逐条试拉**：一个 URL 常常能对上七八条路由，真拉一遍要几十秒，
  /// 而且实例/上游抖一下就全没了。地址直接用当前实例拼，真加订阅时会拉一次，
  /// 通不过会给出具体原因。
  Future<List<FeedCandidate>> _rssHubSiteCandidates(String pageUrl) async {
    final base = activeInstance;
    if (base == null) return const [];
    final List<RssHubMatch> matches;
    try {
      matches = await RssHubRules(
        db,
        // 当前在用的实例排最前，站点规则也从它那儿拉
        instances: [base, ...rsshubInstances.where((b) => b != base)],
      ).match(pageUrl);
    } catch (e) {
      Diag.log('[rsshub] 站点规则匹配失败：$e');
      return const [];
    }
    if (matches.isEmpty) return const [];
    return [
      for (final m in matches)
        FeedCandidate(url: RssHub.join(base, m.route), title: m.label, viaRssHub: true),
    ];
  }

  /// 路由输入：不等网络，直接把这条路由列出来。
  /// 标题用路由凑，内容等添加后的后台刷新再补。
  List<FeedCandidate> _rssHubCandidate(String route) {
    final base = activeInstance;
    if (base == null) {
      throw FeedFormatException(
        '先去 设置 → RSSHub 选一个实例地址（默认是 ${RssHub.official}）',
      );
    }
    return [
      FeedCandidate(
        url: RssHub.join(base, route),
        title: FeedService._titleFromRoute(route),
        viaRssHub: true,
      ),
    ];
  }

  static FeedCandidate _candidateOf(String url, ParsedFeed feed, {DiscoveredFeed? seed}) {
    DateTime? latest;
    for (final item in feed.items) {
      final t = item.publishedAt;
      if (t != null && (latest == null || t.isAfter(latest))) latest = t;
    }
    final label = seed?.label?.trim();
    return FeedCandidate(
      url: url,
      title: feed.title.isEmpty ? (label ?? url) : feed.title,
      label: (label == null || label.isEmpty) ? null : label,
      sourceLabel: seed?.source,
      siteUrl: feed.siteUrl,
      itemCount: feed.items.length,
      latest: latest,
    );
  }

  static String _platformLabel(String pageUrl) {
    final host = Uri.tryParse(pageUrl)?.host.toLowerCase() ?? '';
    if (host.contains('youtube.') || host == 'youtu.be') return 'YouTube';
    if (host.endsWith('.substack.com')) return 'Substack';
    if (host == 'medium.com') return 'Medium';
    if (host.endsWith('blogspot.com')) return 'Blogger';
    return '平台规则';
  }

  static String _seedKey(String url) {
    final u = Uri.tryParse(url.trim());
    if (u == null) return url.trim();
    var path = u.path;
    if (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    return u.replace(path: path, fragment: '').toString();
  }

  /// 各平台的固定订阅地址（YouTube / Substack / Medium / Blogger）。
  /// YouTube 的新版 URL 里没带频道 ID，只能从页面 HTML 里抠一个。
  static List<String> platformFeedUrls(String pageUrl, {String? html}) {
    final u = Uri.tryParse(pageUrl);
    if (u == null || u.host.isEmpty) return const [];
    final host = u.host.toLowerCase();
    final out = <String>[];

    if (host == 'youtube.com' || host.endsWith('.youtube.com')) {
      final segs = u.pathSegments;
      if (segs.length >= 2 && segs[0] == 'channel') {
        out.add('https://www.youtube.com/feeds/videos.xml?channel_id=${segs[1]}');
      } else if (html != null) {
        final m = RegExp(r'"channelId":"(UC[\w-]{20,26})"').firstMatch(html);
        if (m != null) {
          out.add('https://www.youtube.com/feeds/videos.xml?channel_id=${m.group(1)}');
        }
      }
    }

    if (host.endsWith('.substack.com')) {
      out.add('${u.origin}/feed');
    }

    if (host == 'medium.com' && u.pathSegments.isNotEmpty) {
      out.add('https://medium.com/feed/${u.pathSegments.first}');
    }

    if (host.endsWith('blogspot.com')) {
      out.add('${u.origin}/feeds/posts/default?alt=rss');
    }

    return out;
  }

  /// 全部刷新
  Future<List<FeedRefreshResult>> refreshAll({int concurrency = 4}) =>
      refreshFeeds(db.feeds(), concurrency: concurrency);

  /// 刷新指定的几个源（订阅 / 文件夹 / 全部都走这里），并发 4，单个失败不影响其它
  Future<List<FeedRefreshResult>> refreshFeeds(
    List<Feed> feeds, {
    int concurrency = 4,
  }) async {
    final results = <FeedRefreshResult>[];
    var index = 0;

    Future<void> worker() async {
      while (true) {
        final i = index++;
        if (i >= feeds.length) return;
        final f = feeds[i];
        try {
          results.add(await refresh(f));
        } catch (e) {
          results.add(FeedRefreshResult(feedId: f.id, added: 0, error: e.toString()));
        }
      }
    }

    await Future.wait(List.generate(concurrency, (_) => worker()));
    return results;
  }

  /// 认领老订阅：URL 落在已知 RSSHub 实例下、但还没记过实例的，补上 base
  Feed _adopt(Feed feed) {
    if (feed.rsshubBase != null) return feed;
    final guess = RssHub.matchBase(feed.url, rsshubInstances);
    if (guess == null) return feed;
    db.updateFeedRssHubBase(feed.id, url: feed.url, base: guess);
    return db.feed(feed.id) ?? feed;
  }

  /// 抓订阅源。超时/握手失败会重试——本地代理偶发抽风，
  /// 一次失败就记成"订阅坏了"太冤。
  Future<(String, String)> _get(
    String url, {
    ProxyMode mode = ProxyMode.auto,
    Duration timeout = const Duration(seconds: 25),
    int? maxAttempts,
  }) async {
    Object? lastError;
    final attempts = maxAttempts ?? Net.attemptsFor(mode);
    for (var attempt = 0; attempt < attempts; attempt++) {
      final viaProxy = Net.routeFor(attempt, mode: mode);
      try {
        final res = await Net.clientFor(useProxy: viaProxy).get(
          Uri.parse(url),
          headers: _feedHeaders,
        ).timeout(timeout);

        if (res.statusCode >= 400) {
          // 挑战页通常是 200，这里只处理真正的错误码
          throw FeedFormatException(switch (res.statusCode) {
            401 || 403 => '站点拒绝了请求（HTTP ${res.statusCode}）',
            404 || 410 => '订阅地址不存在了（HTTP ${res.statusCode}）',
            429 => '请求太频繁（HTTP 429），稍后再试',
            final code when code >= 500 => '站点服务器出错（HTTP $code）',
            final code => '抓取失败（HTTP $code）',
          });
        }
        final body = decodeBody(res);
        final finalUrl = res.request?.url.toString() ?? url;

        // 被 hashcash PoW 挡住：解完再请求一次
        if (looksLikeBotChallenge(body)) {
          final solved = await PowGate.solve(
            Net.clientFor(useProxy: viaProxy),
            Uri.parse(url),
          );
          if (solved) {
            final retry = await Net.clientFor(useProxy: viaProxy)
                .get(Uri.parse(url), headers: _feedHeaders)
                .timeout(timeout);
            if (retry.statusCode < 400) {
              return (decodeBody(retry), retry.request?.url.toString() ?? url);
            }
          }
        }
        return (body, finalUrl);
      } on FeedFormatException {
        rethrow;
      } catch (e) {
        // SocketException / HandshakeException / TimeoutException
        lastError = e;
        if (!Net.isNetworkError(e)) rethrow;
        if (attempt < attempts - 1) {
          await Future<void>.delayed(Duration(milliseconds: 500 * (attempt + 1)));
        }
      }
    }
    throw FeedFormatException(_describeNetworkError(lastError));
  }

  static const _feedHeaders = {
    'User-Agent': kUserAgent,
    'Accept': 'application/rss+xml, application/atom+xml, application/xml, '
        'text/xml, text/html;q=0.8, */*;q=0.5',
  };

  static String _describeNetworkError(Object? e) {
    final text = '$e';
    if (text.contains('timed out') || text.contains('TimeoutException')) {
      return '连接超时：站点无响应，境外源需要在设置里配代理';
    }
    if (text.contains('HandshakeException')) {
      return 'TLS 握手失败：代理可能不稳定，稍后再试';
    }
    if (text.contains('SocketException')) {
      return '连不上：检查网络或代理设置';
    }
    return '抓取失败：$text';
  }

  static String _normalize(String raw) {
    var s = raw.trim();
    if (s.isEmpty) throw FeedFormatException('地址为空');
    if (!s.contains('://')) s = 'https://$s';
    final uri = Uri.tryParse(s);
    if (uri == null || uri.host.isEmpty) throw FeedFormatException('地址无效：$raw');
    return uri.toString();
  }

  static String? _originOf(String url) {
    final u = Uri.tryParse(url);
    if (u == null) return null;
    return '${u.scheme}://${u.host}';
  }

  static String? _guessIcon(String? siteUrl) {
    final origin = siteUrl == null ? null : _originOf(siteUrl);
    if (origin == null) return null;
    return '$origin/favicon.ico';
  }

  /// 从站点 HTML 里找候选订阅地址，保留 <link title="..."> 之类的标注方便区分。
  static List<DiscoveredFeed> discoverFeedLinks(String html, String baseUrl) {
    final base = Uri.tryParse(baseUrl);
    final out = <DiscoveredFeed>[];
    final seen = <String>{};
    void add(String? url, {String? label, required String source}) {
      if (url == null || url.isEmpty) return;
      final abs = base?.resolve(url).toString() ?? url;
      final key = _seedKey(abs);
      if (!seen.add(key)) return;
      final clean = label?.trim();
      out.add(DiscoveredFeed(
        url: abs,
        label: (clean == null || clean.isEmpty) ? null : clean,
        source: source,
      ));
    }

    final tagRe = RegExp(r'<link\b[^>]*>', caseSensitive: false);
    for (final m in tagRe.allMatches(html)) {
      final tag = m.group(0)!;
      final rel = _attr(tag, 'rel')?.toLowerCase() ?? '';
      if (!rel.split(RegExp(r'\s+')).contains('alternate')) continue;
      final type = _attr(tag, 'type')?.toLowerCase() ?? '';
      if (!RegExp(r'application/(rss|atom)\+xml').hasMatch(type)) continue;
      final href = _attr(tag, 'href');
      if (href == null) continue;
      var label = _attr(tag, 'title');
      if (label == null || label.trim().isEmpty) {
        label = type.contains('atom') ? 'Atom' : 'RSS';
      }
      add(href, label: label, source: '页面声明');
    }

    if (base != null) {
      for (final path in const [
        '/feed',
        '/feed/',
        '/rss',
        '/rss.xml',
        '/atom.xml',
        '/feed.xml',
        '/index.xml',
        '/feeds/posts/default',
        '/?feed=rss2',
      ]) {
        add(base.resolve(path).toString(), source: '常见地址');
      }
    }
    return out;
  }

  static String? _attr(String tag, String name) {
    final re = RegExp(
      '\\b$name\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\'|([^\\s>]+))',
      caseSensitive: false,
    );
    final m = re.firstMatch(tag);
    if (m == null) return null;
    return m.group(1) ?? m.group(2) ?? m.group(3);
  }

  /// 兼容旧调用：只要地址列表
  static List<String> discoverFeedUrls(String html, String baseUrl) =>
      [for (final f in discoverFeedLinks(html, baseUrl)) f.url];

  static int _now() => DateTime.now().millisecondsSinceEpoch;
}
