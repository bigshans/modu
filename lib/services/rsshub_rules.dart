import 'dart:async';
import 'dart:convert';

import '../data/db.dart';
import 'diag.dart';
import 'net.dart';
import 'rsshub.dart';

/// 手动导入规则时的失败原因，直接拿去显示
class RssHubRulesException implements Exception {
  const RssHubRulesException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// 一条匹配出来的 RSSHub 路由
class RssHubMatch {
  const RssHubMatch({
    required this.site,
    required this.title,
    required this.route,
  });

  /// 站点名（规则里的 `_name`），可能是空的
  final String site;

  /// 这条路由管什么，比如「UP 主动态」
  final String title;

  /// 已经填好参数的路径，例如 /bilibili/user/dynamic/123456
  final String route;

  /// 订阅列表里显示的名字
  String get label => [site, title].where((s) => s.isNotEmpty).join(' · ');

  @override
  String toString() => '$label → $route';
}

/// 路由库里的一条：站点 + 路由模板 + 参数
class RssHubRouteTemplate {
  const RssHubRouteTemplate({
    required this.site,
    required this.host,
    required this.subdomain,
    required this.title,
    required this.target,
    this.description = '',
  });

  /// 站点名（规则里的 _name），可能为空
  final String site;

  /// 规则归属域名，例如 bilibili.com
  final String host;

  /// 规则子域标识：'.' / 'www' / 'space' / 'gist' …
  final String subdomain;

  /// 这条路由管什么，例如「UP 主动态」
  final String title;

  /// 路由模板，例如 /bilibili/user/dynamic/:uid
  final String target;

  final String description;

  String get label => [site, title].where((s) => s.isNotEmpty).join(' · ');

  String get hostLabel => switch (subdomain) {
    '.' || 'www' || '' => host,
    _ => '$subdomain.$host',
  };

  /// 模板里需要填的参数（按出现顺序），值为是否可选
  Map<String, bool> get params => RssHubRules.routeParams(target);

  String? fill(Map<String, String> values) => RssHubRules.fillRoute(target, values);

  @override
  String toString() => '$label → $target';
}

/// RSSHub Radar 的站点规则：给一个网页地址，找出这站点能用哪些 RSSHub 路由。
///
/// 规则来自实例的 `/api/radar/rules`（就是 RSSHub Radar 浏览器扩展用的那份，
/// 1MB 出头，上千个站点），本地缓存七天。数据量不小，所以只在「用户粘的是网页、
/// 自己又没找到现成订阅源」的时候才去拉——正常订阅不受影响。
class RssHubRules {
  RssHubRules(this.db, {this.instances = const []});

  final Db db;
  final List<String> instances;

  static const _cacheKey = 'rsshubRadarRules';
  static const _fetchedKey = 'rsshubRadarFetchedAt';
  static const _countKey = 'rsshubRadarCount';
  static const _urlKey = 'rsshubRadarUrl';
  static const _ttl = Duration(days: 7);

  /// 每个地址最多等这么久，整体最多等 [_deadline]
  static const _fetchTimeout = Duration(seconds: 10);
  static const _deadline = Duration(seconds: 20);
  static const _parallel = 4;

  /// 1MB JSON 解析一次不便宜，进程内留一份
  static Map<String, dynamic>? _memory;
  static int _memoryAt = 0;
  static final Map<String, RegExp> _regexCache = {};
  static final Map<String, List<String>> _namesCache = {};
  static const _maxRegexCache = 20000;

  /// 缓存里有几个站点（0 = 还没下载过）
  static int cachedCount(Db db) => int.tryParse(db.setting(_countKey) ?? '') ?? 0;

  static DateTime? fetchedAt(Db db) {
    final at = int.tryParse(db.setting(_fetchedKey) ?? '');
    return at == null || at <= 0 ? null : DateTime.fromMillisecondsSinceEpoch(at);
  }

  /// 给这个网址找可用的 RSSHub 路由。拉不到规则就返回空——调用方当没这回事。
  Future<List<RssHubMatch>> match(String rawUrl, {int limit = 8}) async {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || uri.host.isEmpty) return const [];
    final rules = await _load();
    if (rules.isEmpty) return const [];
    return matchRules(rules, uri, limit: limit);
  }

  /// 把规则表展开成可搜索的路由库（不知道路由时手动找）
  Future<List<RssHubRouteTemplate>> catalog() async {
    final rules = await _load();
    return catalogFromRules(rules);
  }

  /// 纯函数版：规则表 → 路由模板列表，去重后按站点/标题排序
  static List<RssHubRouteTemplate> catalogFromRules(Map<String, dynamic> rules) {
    final out = <RssHubRouteTemplate>[];
    final seen = <String>{};
    rules.forEach((host, rule) {
      if (rule is! Map) return;
      final site = rule['_name'] is String ? rule['_name'] as String : '';
      rule.forEach((sub, items) {
        if (sub is! String || sub.startsWith('_')) return;
        if (items is! List) return;
        for (final item in items) {
          // 坏掉的一条跳过就行，别把同组后面合法的路由一起丢掉
          if (item is! Map) continue;
          final target = item['target'];
          if (target is! String || !target.startsWith('/')) continue;
          final title = item['title'] is String ? item['title'] as String : '';
          final description =
              item['description'] is String ? item['description'] as String : '';
          // 同一个路由常在多个子域下重复声明，按站点 + 标题 + 模板去重
          if (!seen.add('$site|$title|$target')) continue;
          out.add(RssHubRouteTemplate(
            site: site,
            host: host,
            subdomain: sub,
            title: title,
            target: target,
            description: description,
          ));
        }
      });
    });
    out.sort((a, b) {
      final bySite = a.site.toLowerCase().compareTo(b.site.toLowerCase());
      if (bySite != 0) return bySite;
      return a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });
    return out;
  }

  /// 关键词搜索路由库：空白分隔多个词，全部命中才算；标题/站点命中排前面
  static List<RssHubRouteTemplate> searchCatalog(
    List<RssHubRouteTemplate> catalog,
    String raw, {
    int? limit,
  }) {
    final q = raw.trim().toLowerCase();
    if (q.isEmpty) {
      return limit == null ? catalog : catalog.take(limit).toList(growable: false);
    }
    final terms = q.split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList();
    if (terms.isEmpty) {
      return limit == null ? catalog : catalog.take(limit).toList(growable: false);
    }

    final scored = <({int score, int index, RssHubRouteTemplate entry})>[];
    for (var i = 0; i < catalog.length; i++) {
      final e = catalog[i];
      final site = e.site.toLowerCase();
      final title = e.title.toLowerCase();
      final target = e.target.toLowerCase();
      final host = e.host.toLowerCase();
      final desc = e.description.toLowerCase();
      final hay = '$site $title $target $host ${e.subdomain} $desc';
      var score = 0;
      var ok = true;
      for (final term in terms) {
        if (!hay.contains(term)) {
          ok = false;
          break;
        }
        if (title.contains(term)) {
          score += 20;
        } else if (site.contains(term)) {
          score += 15;
        } else if (target.contains(term)) {
          score += 10;
        } else if (host.contains(term)) {
          score += 8;
        } else {
          score += 1;
        }
      }
      if (!ok) continue;
      scored.add((score: score, index: i, entry: e));
    }
    scored.sort((a, b) => a.score != b.score ? b.score.compareTo(a.score) : a.index - b.index);
    final all = [for (final s in scored) s.entry];
    return limit == null ? all : all.take(limit).toList(growable: false);
  }

  /// 模板里要填的参数（保持出现顺序）：name → 是否可选
  static Map<String, bool> routeParams(String target) {
    final cleaned = target.replaceAll(RegExp(r'\{[^}]*\}'), '');
    final out = <String, bool>{};
    for (final m in _routeParamPattern.allMatches(cleaned)) {
      final name = m.group(2)!;
      final optional = m.group(3) == '?';
      out[name] = (out[name] ?? false) || optional;
    }
    return out;
  }

  static final _routeParamPattern = RegExp(r'([:*])([A-Za-z0-9_]+)(\?)?');

  /// 把模板里的 :param / *param / 可选 ? 填成最终路由；缺必填参数返回 null
  static String? fillRoute(String target, Map<String, String> values) {
    final cleaned = target.replaceAll(RegExp(r'\{[^}]*\}'), '');
    var q = -1;
    for (var i = 0; i < cleaned.length; i++) {
      if (cleaned[i] != '?') continue;
      if (RegExp(r':[A-Za-z0-9_]+$').hasMatch(cleaned.substring(0, i))) continue;
      q = i;
      break;
    }
    final path = q < 0 ? cleaned : cleaned.substring(0, q);
    final query = q < 0 ? '' : cleaned.substring(q + 1);

    final out = <String>[];
    for (final seg in path.split('/')) {
      if (seg.isEmpty) {
        out.add(seg);
        continue;
      }
      final tokens = _routeParamPattern.allMatches(seg).toList();
      if (tokens.isEmpty) {
        out.add(seg);
        continue;
      }
      final buf = StringBuffer();
      var last = 0;
      var missingOptional = false;
      for (final m in tokens) {
        buf.write(seg.substring(last, m.start));
        final name = m.group(2)!;
        final optional = m.group(3) == '?';
        final value = (values[name] ?? '').trim();
        if (value.isEmpty) {
          if (optional) {
            missingOptional = true;
          } else {
            return null;
          }
        } else {
          buf.write(value);
        }
        last = m.end;
      }
      buf.write(seg.substring(last));
      if (missingOptional) break;
      out.add(buf.toString());
    }
    var route = out.join('/');
    if (route.isEmpty) route = '/';

    if (query.isNotEmpty) {
      final kept = <String>[];
      for (final pair in query.split('&')) {
        if (pair.isEmpty) continue;
        final tokens = _routeParamPattern.allMatches(pair).toList();
        if (tokens.isEmpty) {
          kept.add(pair);
          continue;
        }
        final buf = StringBuffer();
        var last = 0;
        var drop = false;
        for (final m in tokens) {
          buf.write(pair.substring(last, m.start));
          final name = m.group(2)!;
          final optional = m.group(3) == '?';
          final value = (values[name] ?? '').trim();
          if (value.isEmpty) {
            if (optional) {
              drop = true;
            } else {
              return null;
            }
          } else {
            buf.write(value);
          }
          last = m.end;
        }
        buf.write(pair.substring(last));
        if (!drop) kept.add(buf.toString());
      }
      if (kept.isNotEmpty) route = '$route?${kept.join('&')}';
    }
    return route;
  }

  // ------------------------------------------------------------------ 取规则

  Future<Map<String, dynamic>> _load() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_memory != null && now - _memoryAt < _ttl.inMilliseconds) return _memory!;

    final cachedAt = int.tryParse(db.setting(_fetchedKey) ?? '') ?? 0;
    final cached = db.cached(_cacheKey);
    if (cached != null && cached.length > 2 && now - cachedAt < _ttl.inMilliseconds) {
      final parsed = _decode(cached);
      if (parsed.isNotEmpty) {
        _memory = parsed;
        _memoryAt = cachedAt;
        return parsed;
      }
    }

    final fetched = await _download();
    if (fetched.isNotEmpty) return fetched;

    // 全都拉不到：过期缓存也比没有强
    if (cached != null && cached.length > 2) {
      final parsed = _decode(cached);
      if (parsed.isNotEmpty) {
        _memory = parsed;
        _memoryAt = now;
        return parsed;
      }
    }
    return const {};
  }

  /// 忽略缓存直接拉一次（设置页「更新规则」/ 预下载用）。返回站点数，失败 -1。
  Future<int> refresh() async {
    final fetched = await _download();
    return fetched.isEmpty ? -1 : fetched.length;
  }

  /// 规则来源的候选地址：用户指定过的自定义地址排最前，然后挨个实例。
  List<String> ruleUrls() => [
    if (_customUrl(db) != null) _customUrl(db)!,
    for (final base in instances) '${RssHub.stripSlash(base)}/api/radar/rules',
  ];

  static String? _customUrl(Db db) {
    final v = db.setting(_urlKey);
    return (v == null || v.trim().isEmpty) ? null : v.trim();
  }

  Future<Map<String, dynamic>> _download() async {
    final urls = ruleUrls();
    if (urls.isEmpty) return const {};

    // 同时试几个实例：第一个给出有效规则的赢。
    // 挨个等超时的话，一串挂掉的实例能把人卡上好几分钟。
    final done = Completer<Map<String, dynamic>>();
    var next = 0;
    var active = 0;

    void launch() {
      while (active < _parallel && next < urls.length && !done.isCompleted) {
        final url = urls[next++];
        active++;
        _fetchRules(url).then((rules) {
          if (rules != null && !done.isCompleted) done.complete(rules);
        }).whenComplete(() {
          active--;
          if (done.isCompleted) return;
          launch();
          if (active == 0 && next >= urls.length) done.complete(const {});
        });
      }
    }

    launch();
    // 硬截止：再慢也就等到这里，之后用过期缓存（如果有）
    final rules = await done.future.timeout(_deadline, onTimeout: () => const {});
    if (rules.isNotEmpty) _store(rules);
    return rules;
  }

  Future<Map<String, dynamic>?> _fetchRules(String url) async {
    final res = await _fetchText(url);
    final body = res.body;
    if (body == null) {
      if (res.error != null) Diag.log('[rsshub] $url：${res.error}');
      return null;
    }
    return _parseToRules(body);
  }

  /// 和抓订阅一样换路：先按配置的代理，网络层失败/超时再试直连
  Future<({String? body, String? error})> _fetchText(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) {
      return (body: null, error: '地址无效');
    }
    final routes = Net.hasProxy ? const [true, false] : const [false];
    String? error;
    for (final viaProxy in routes) {
      try {
        final res = await Net.clientFor(useProxy: viaProxy)
            .get(uri, headers: const {'Accept': 'application/json'})
            .timeout(_fetchTimeout);
        if (res.statusCode >= 400) {
          error = res.statusCode == 403 || res.statusCode == 503
              ? 'HTTP ${res.statusCode}，可能被人机验证拦了'
              : 'HTTP ${res.statusCode}';
          Diag.log('[rsshub] $url → $error');
          return (body: null, error: error);
        }
        final text = utf8.decode(res.bodyBytes, allowMalformed: true);
        if (_looksLikeHtml(text)) {
          return (body: null, error: '返回的是网页，不是规则 JSON（可能被人机验证拦了）');
        }
        return (body: text, error: null);
      } catch (e) {
        error = '连不上';
        Diag.log('[rsshub] $url（${viaProxy ? '代理' : '直连'}）失败：$e');
      }
    }
    return (body: null, error: error);
  }

  static bool _looksLikeHtml(String text) {
    final head = text.trimLeft().toLowerCase();
    return head.startsWith('<!doctype') || head.startsWith('<html') || head.startsWith('<');
  }

  static Map<String, dynamic>? _parseToRules(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    try {
      final raw = jsonDecode(trimmed);
      if (raw is! Map<String, dynamic>) return null;
      final rules = _trim(raw);
      return rules.isEmpty ? null : rules;
    } catch (_) {
      return null;
    }
  }

  void _store(Map<String, dynamic> rules) {
    final now = DateTime.now().millisecondsSinceEpoch;
    db.setCached(_cacheKey, jsonEncode(rules));
    db.setSetting(_fetchedKey, '$now');
    db.setSetting(_countKey, '${rules.length}');
    _memory = rules;
    _memoryAt = now;
    Diag.log('[rsshub] 站点规则已更新：${rules.length} 个站点');
  }

  /// 手动导入：可以粘规则 JSON 本身，也可以粘一个能取到它的地址
  /// （自己的镜像、带 key 的实例地址都行）。返回站点数。
  Future<int> importRules(String input) async {
    final text = input.trim();
    if (text.isEmpty) throw const RssHubRulesException('内容是空的');

    if (text.startsWith('http://') || text.startsWith('https://')) {
      final res = await _fetchText(text);
      if (res.body == null) {
        throw RssHubRulesException(
          '这个地址取不到规则：${res.error ?? '未知原因'}',
        );
      }
      final rules = _parseToRules(res.body!);
      if (rules == null) {
        throw const RssHubRulesException('地址返回的不是 RSSHub 站点规则（需要 /api/radar/rules 的 JSON）');
      }
      db.setSetting(_urlKey, text);
      _store(rules);
      return rules.length;
    }

    if (_looksLikeHtml(text)) {
      throw const RssHubRulesException(
        '粘进来的是网页，不是规则 JSON——多半是从 rsshub.app 下载时被人机验证拦了，'
        '换一个镜像实例的 /api/radar/rules 再试',
      );
    }
    final rules = _parseToRules(text);
    if (rules == null) {
      throw const RssHubRulesException('不是有效的规则 JSON：需要实例 /api/radar/rules 的返回内容');
    }
    _store(rules);
    return rules.length;
  }

  /// 自定义规则地址（导入过 URL 才会有）
  static String? customUrl(Db db) => _customUrl(db);

  /// 界面上给用户看的「规则从哪来」：自定义地址优先，否则用当前在用的实例
  static String? suggestedUrl(Db db, String? active) {
    final custom = _customUrl(db);
    if (custom != null) return custom;
    if (active == null) return null;
    return '${RssHub.stripSlash(active)}/api/radar/rules';
  }

  static Map<String, dynamic> _decode(String text) {
    try {
      final raw = jsonDecode(text);
      return raw is Map<String, dynamic> ? raw : const {};
    } catch (_) {
      return const {};
    }
  }

  /// 只留匹配要用的字段，1MB 能砍掉一大半（docs 链接、正则之类的都扔掉）
  static Map<String, dynamic> _trim(Map<String, dynamic> raw) {
    final out = <String, dynamic>{};
    raw.forEach((host, rule) {
      if (rule is! Map) return;
      final entry = <String, dynamic>{};
      final name = rule['_name'];
      if (name is String && name.isNotEmpty) entry['_name'] = name;
      rule.forEach((sub, items) {
        if (sub.startsWith('_')) return;
        if (items is! List) return;
        final list = <Map<String, dynamic>>[];
        for (final item in items) {
          if (item is! Map) continue;
          final target = item['target'];
          if (target is! String || !target.startsWith('/')) continue;
          final sources = <String>[];
          final source = item['source'];
          if (source is String) {
            sources.add(source);
          } else if (source is List) {
            for (final one in source) {
              if (one is String) sources.add(one);
            }
          }
          if (sources.isEmpty) continue;
          list.add({
            'title': item['title'] is String ? item['title'] : '',
            'source': sources,
            'target': target,
            if (item['description'] is String && (item['description'] as String).isNotEmpty)
              'description': item['description'],
          });
        }
        if (list.isNotEmpty) entry[sub] = list;
      });
      if (entry.length > (entry.containsKey('_name') ? 1 : 0)) out[host] = entry;
    });
    return out;
  }

  // ------------------------------------------------------------------ 匹配

  /// 纯函数版，方便单测。
  ///
  /// 分两步：
  /// 1. **整条路径**对上规则（最准）；
  /// 2. 没有的话，只拿路径的前几段去对，剩下的段当提示词挑路由。
  ///    比如 `space.bilibili.com/173323339/dynamic`：规则里只写了 `/:uid`，
  ///    剩下的 `dynamic` 正好出现在「UP 主动态」的目标里，那条排最前。
  ///    不这么做的话，用户粘一个具体页面（带 /dynamic、/video、/reply 后缀）
  ///    就什么都匹配不到——而这恰恰是最常粘的那类地址。
  static List<RssHubMatch> matchRules(
    Map<String, dynamic> rules,
    Uri url, {
    int limit = 8,
  }) {
    final labels = url.host.toLowerCase().split('.');
    if (labels.length < 2) return const [];
    final paths = <String>[
      url.path.isEmpty ? '/' : url.path,
      if (url.hasQuery) '${url.path}?${url.query}',
      if (url.hasFragment) '${url.path}#${url.fragment}',
    ];

    // 从最具体的域名往外试：space.bilibili.com → bilibili.com
    for (var i = 0; i < labels.length - 1; i++) {
      final key = labels.sublist(i).join('.');
      final rule = rules[key];
      if (rule is! Map) continue;

      final sub = i == 0 ? '.' : labels.sublist(0, i).join('.');
      final subKeys = <String>[];
      void addSub(String s) {
        if (rule.containsKey(s) && !subKeys.contains(s)) subKeys.add(s);
      }

      addSub(sub);
      // 规则作者写 `www` 还是 `.` 全看心情，互相兜一下
      if (sub == 'www') {
        addSub('.');
      } else if (sub == '.') {
        addSub('www');
      }
      if (subKeys.isEmpty) continue;

      final site = rule['_name'] is String ? rule['_name'] as String : '';
      final exact = _collect(rule, subKeys, site, paths, limit);
      if (exact.isNotEmpty) return exact;

      // 退一步：只对路径前缀。从长到短试，先命中的那一档最具体。
      final segs = url.pathSegments.where((s) => s.isNotEmpty).toList();
      for (var take = segs.length - 1; take >= 1; take--) {
        final prefix = '/${segs.take(take).join('/')}';
        final loose = _collect(rule, subKeys, site, [prefix], 500);
        if (loose.isEmpty) continue;
        return _rankByLeftover(loose, segs.skip(take), limit);
      }
    }
    return const [];
  }

  static List<RssHubMatch> _collect(
    Map<dynamic, dynamic> rule,
    List<String> subKeys,
    String site,
    List<String> paths,
    int limit,
  ) {
    final out = <RssHubMatch>[];
    final seen = <String>{};
    for (final subKey in subKeys) {
      final items = rule[subKey];
      if (items is! List) continue;
      for (final item in items) {
        if (item is! Map) continue;
        final target = item['target'];
        final sources = item['source'];
        if (target is! String || sources is! List) continue;
        for (final path in paths) {
          Map<String, String>? params;
          for (final source in sources) {
            if (source is! String) continue;
            params = _matchSource(source, path);
            if (params != null) break;
          }
          if (params == null) continue;
          final route = _expandTarget(target, params);
          if (route == null || !route.startsWith('/')) continue;
          if (!seen.add(route)) continue;
          out.add(RssHubMatch(
            site: site,
            title: item['title'] is String ? item['title'] as String : '',
            route: route,
          ));
          if (out.length >= limit) return out;
        }
      }
    }
    return out;
  }

  /// 路径里没用上的那几段拿来当提示词：目标路径 / 标题里出现的排前面。
  /// `/173323339/dynamic` 里剩下的 `dynamic` 会把「UP 主动态」顶到第一位。
  static List<RssHubMatch> _rankByLeftover(
    List<RssHubMatch> list,
    Iterable<String> leftover,
    int limit,
  ) {
    final words = [
      for (final s in leftover)
        if (s.length > 1) s.toLowerCase(),
    ];
    if (words.isEmpty) return list.take(limit).toList(growable: false);

    final scored = <({int score, int index, RssHubMatch match})>[];
    for (var i = 0; i < list.length; i++) {
      final m = list[i];
      final hay = '${m.route} ${m.title}'.toLowerCase();
      var score = 0;
      for (final w in words) {
        if (hay.contains(w)) score += 10;
      }
      scored.add((score: score, index: i, match: m));
    }
    scored.sort((a, b) => b.score != a.score ? b.score - a.score : a.index - b.index);
    return [for (final s in scored.take(limit)) s.match];
  }

  /// 规则里的 source 是路由表达式：`:name` 一段、`*name` 剩下全部、
  /// 末尾的 `/:name` 可以不写（Radar 也是这么放宽的，老规则很多没标可选）
  static Map<String, String>? _matchSource(String source, String path) {
    for (final variant in _sourceVariants(source)) {
      final re = _regexFor(variant);
      if (re == null) continue;
      final m = re.firstMatch(path);
      if (m == null) continue;
      final params = <String, String>{};
      for (final name in _namesOf(variant)) {
        final v = m.namedGroup(name);
        if (v != null && v.isNotEmpty) params[name] = v;
      }
      return params;
    }
    return null;
  }

  static List<String> _sourceVariants(String source) {
    final out = <String>[source];
    var s = source;
    while (true) {
      final m = RegExp(r'/:[\w]+\??$').firstMatch(s);
      if (m == null) break;
      s = s.substring(0, m.start);
      if (s.isEmpty) s = '/';
      if (!out.contains(s)) out.add(s);
    }
    return out;
  }

  static RegExp? _regexFor(String source) {
    final cached = _regexCache[source];
    if (cached != null) return cached;
    try {
      final re = RegExp('^${_patternToRegex(source)}/?\$');
      if (_regexCache.length > _maxRegexCache) _regexCache.clear();
      _regexCache[source] = re;
      return re;
    } catch (_) {
      return null;
    }
  }

  static String _patternToRegex(String source) {
    final buf = StringBuffer();
    var i = 0;
    while (i < source.length) {
      final c = source[i];
      if (c == ':') {
        final m = RegExp(r'[A-Za-z0-9_]+').matchAsPrefix(source, i + 1);
        if (m == null) {
          buf.write(r'\:');
          i++;
          continue;
        }
        final name = m.group(0)!;
        i = m.end;
        var optional = false;
        if (i < source.length && source[i] == '?') {
          optional = true;
          i++;
        }
        buf.write('(?<$name>[^/?#]+)${optional ? '?' : ''}');
        continue;
      }
      if (c == '*') {
        final m = RegExp(r'[A-Za-z0-9_]+').matchAsPrefix(source, i + 1);
        if (m != null) {
          buf.write('(?<${m.group(0)}>.*)');
          i = m.end;
        } else {
          buf.write('.*');
          i++;
        }
        continue;
      }
      buf.write(RegExp.escape(c));
      i++;
    }
    return buf.toString();
  }

  static List<String> _namesOf(String source) {
    final cached = _namesCache[source];
    if (cached != null) return cached;
    final names = <String>[];
    for (final m in RegExp(r'[:*]([A-Za-z0-9_]+)').allMatches(source)) {
      final name = m.group(1)!;
      if (!names.contains(name)) names.add(name);
    }
    _namesCache[source] = names;
    return names;
  }

  /// 把参数填进 target。缺必需参数 → 这条路由不成立（返回 null）；
  /// 缺带 `?` 的可选参数 → 从那儿往后全砍掉（和 Radar 的规则一致）。
  static String? _expandTarget(String target, Map<String, String> params) {
    // target 里可能有正则约束：/:name{(@x/)?y} → /:name
    final cleaned = target.replaceAll(RegExp(r'\{[^}]*\}'), '');
    // 找真正的 query 起点：`/:category?` 里的 `?` 是「可选参数」，不是 query
    var q = -1;
    for (var i = 0; i < cleaned.length; i++) {
      if (cleaned[i] != '?') continue;
      if (RegExp(r':[A-Za-z0-9_]+$').hasMatch(cleaned.substring(0, i))) continue;
      q = i;
      break;
    }
    final path = q < 0 ? cleaned : cleaned.substring(0, q);
    final query = q < 0 ? '' : cleaned.substring(q);
    final out = <String>[];
    var dropped = false;

    for (final seg in path.split('/')) {
      if (seg.isEmpty) {
        out.add(seg);
        continue;
      }
      if (!seg.startsWith(':')) {
        out.add(seg);
        continue;
      }
      var name = seg.substring(1);
      var optional = false;
      if (name.endsWith('*')) name = name.substring(0, name.length - 1);
      if (name.endsWith('?')) {
        optional = true;
        name = name.substring(0, name.length - 1);
      }
      final value = params[name];
      if (value == null || value.isEmpty) {
        if (optional) {
          dropped = true;
          break;
        }
        return null;
      }
      out.addAll(value.split('/'));
    }

    final result = out.join('/');
    if (dropped) return result.isEmpty ? '/' : result;
    if (RegExp(r'/:[\w]+').hasMatch(result)) return null; // 还有没填的
    return result + query;
  }
}
