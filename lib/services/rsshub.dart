import 'dart:convert';

import 'net.dart';

/// RSSHub：用户自己填实例，程序只做三件事——
/// 1. 从输入里认出「路由」（`rsshub://twitter/user/x`、`/twitter/user/x`、
///    或者某个实例下的完整地址）
/// 2. 把路由拼到可用的实例上
/// 3. 换实例时，把已有订阅的地址一起挪过去（路由部分不动）
///
/// RSSHub 的实例是去中心化的，官方只给演示实例（国内常被 Cloudflare 挡）。
/// 实例列表从官方文档那两张表里远程拉（[fetchOfficialInstances]），
/// 拉不到（离线 / 文档改版）才退回内置的 [defaultInstances]。
class RssHub {
  static const official = 'https://rsshub.app';

  /// 用户还没配置过实例时用这一份（之后会被官方列表远程替换）。
  static const defaultInstances = <String>[
    official,
    'https://rsshub.rssforever.com',
    'https://hub.slarker.me',
    'https://rsshub.pseudoyu.com',
    'https://rsshub.rss.tips',
  ];

  static const scheme = 'rsshub';

  /// 官方文档里列实例的那一页（中英文 + 一个镜像，挨个试）
  static const instancesDocUrls = <String>[
    'https://docs.rsshub.app/zh/guide/instances',
    'https://docs.rsshub.app/guide/instances',
    'https://rsshub-docs-mirror.github.io/zh/guide/instances',
  ];

  /// 从官方文档拉实例列表。返回空列表表示全都没拉成，[error] 说明原因。
  /// 这里不写库——存哪儿、要不要覆盖用户手动改过的列表，由调用方（provider）决定。
  static Future<({List<String> instances, String? error})> fetchOfficialInstances() async {
    final errors = <String>[];
    // 和抓订阅一样换路：先按配置的路线，网络层失败再试另一条
    final routes = Net.hasProxy ? const [true, false] : const [false];
    for (final url in instancesDocUrls) {
      final host = Uri.tryParse(url)?.host ?? url;
      for (final viaProxy in routes) {
        try {
          final res = await Net.clientFor(useProxy: viaProxy)
              .get(Uri.parse(url), headers: const {'Accept': 'text/html'})
              .timeout(const Duration(seconds: 10));
          if (res.statusCode >= 400) {
            errors.add('$host（HTTP ${res.statusCode}）');
            break;
          }
          final list = parseInstancesDoc(utf8.decode(res.bodyBytes, allowMalformed: true));
          if (list.isNotEmpty) return (instances: list, error: null);
          errors.add('$host（页面上没解析出实例）');
          break;
        } catch (_) {
          if (viaProxy == routes.last) errors.add('$host 连不上');
        }
      }
    }
    return (instances: const <String>[], error: errors.join('；'));
  }

  /// 解析官方文档的实例表格。只认每张表第一列——Location / Maintainer
  /// 那几列里也有链接，一股脑全抓会混进维护者主页。
  static List<String> parseInstancesDoc(String html) {
    final tables = RegExp(r'<table\b[^>]*>([\s\S]*?)</table>', caseSensitive: false);
    final rows = RegExp(r'<tr\b[^>]*>([\s\S]*?)</tr>', caseSensitive: false);
    final cells = RegExp(r'<td\b[^>]*>([\s\S]*?)</td>', caseSensitive: false);
    final hrefs = RegExp(r'''href\s*=\s*["']([^"']+)["']''', caseSensitive: false);
    final out = <String>[];
    for (final table in tables.allMatches(html)) {
      for (final row in rows.allMatches(table.group(1)!)) {
        final cell = cells.firstMatch(row.group(1)!);
        if (cell == null) continue;
        final body = cell.group(1)!;
        final one = normalize(hrefs.firstMatch(body)?.group(1) ?? _stripTags(body));
        if (one != null && !out.contains(one)) out.add(one);
      }
    }
    // 官方实例永远排第一，默认选中的就是它
    final officialAt = out.indexOf(official);
    if (officialAt > 0) {
      out.removeAt(officialAt);
      out.insert(0, official);
    }
    return out;
  }

  static String _stripTags(String html) => html
      .replaceAll(RegExp(r'<[^>]*>'), ' ')
      .replaceAll('&amp;', '&')
      .trim();

  /// 去掉结尾斜杠（实例地址统一成这种写法，比较和拼接都靠它）
  static String stripSlash(String url) {
    var s = url.trim();
    while (s.length > 1 && s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  /// 规范化单个实例地址：补 https、去结尾斜杠、拒绝带参数。
  /// 允许带子路径（有人把 RSSHub 挂在 `https://example.com/rsshub`）。
  static String? normalize(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return null;
    if (!s.contains('://')) s = 'https://$s';
    final u = Uri.tryParse(s);
    if (u == null || u.host.isEmpty) return null;
    if (u.scheme != 'http' && u.scheme != 'https') return null;
    if (u.hasQuery || u.hasFragment) return null;
    // Uri 很宽容：'https://not a url' 也能解析成一个百分号编码的 host。
    // 实例地址是拿来拼 URL 的，带空格的一律当写错。
    if (u.host.contains('%') || u.host.contains(' ')) return null;
    if (!u.host.contains(':') && !RegExp(r'^[\w.\-]+$').hasMatch(u.host)) return null;
    final port = u.hasPort ? ':${u.port}' : '';
    return stripSlash('${u.scheme}://${u.host}$port${u.path}');
  }

  /// 解析用户填的一整段文本：一行一个（也容忍逗号）。
  /// 返回可用的实例和写错的那些行——写错的不静默吞掉，交给设置页提示。
  static ({List<String> instances, List<String> invalid}) parseInstances(String raw) {
    final instances = <String>[];
    final invalid = <String>[];
    for (final line in raw.split(RegExp(r'[\r\n,]+'))) {
      final text = line.trim();
      if (text.isEmpty || text.startsWith('#')) continue;
      final one = normalize(text);
      if (one == null) {
        invalid.add(text);
      } else if (!instances.contains(one)) {
        instances.add(one);
      }
    }
    return (instances: instances, invalid: invalid);
  }

  /// 从用户输入里认路由。只有「看起来是 RSSHub」的才返回，普通地址一律 null，
  /// 免得把 `example.com/feed` 这种真实订阅地址误当路由。
  static ({String route, String? base})? parse(String input, List<String> instances) {
    final t = input.trim();
    if (t.isEmpty) return null;

    // rsshub://github/issue/DIYgod/RSSHub
    if (t.toLowerCase().startsWith('$scheme://')) {
      final route = _asRoute(t.substring(scheme.length + 3));
      return route == null ? null : (route: route, base: null);
    }

    // /github/issue/DIYgod/RSSHub（`//host/x` 是省略协议的地址，不算路由）
    if (t.startsWith('/') && !t.startsWith('//')) {
      final route = _asRoute(t);
      return route == null ? null : (route: route, base: null);
    }

    var s = t;
    if (!s.contains('://')) {
      final first = s.split(RegExp(r'[/?#]')).first;
      // 第一段不像域名（没有点、没有端口）：当成裸路由 `github/issue/a/b`
      if (!first.contains('.') && !first.contains(':')) {
        final route = _asRoute(s);
        return route == null ? null : (route: route, base: null);
      }
      s = 'https://$s';
    }

    final u = Uri.tryParse(s);
    if (u == null || u.host.isEmpty) return null;
    final base = matchBase(s, instances);
    if (base == null) return null;
    final route = routeOfFeedUrl(s, base);
    return route.isEmpty ? null : (route: route, base: base);
  }

  /// url 是不是挂在某个已配置实例下？是的话返回那个实例（带子路径的那份）。
  static String? matchBase(String url, List<String> instances) {
    final u = Uri.tryParse(url);
    if (u == null || u.host.isEmpty) return null;
    final port = u.hasPort ? ':${u.port}' : '';
    final text = stripSlash('${u.scheme}://${u.host}$port${u.path}').toLowerCase();
    String? hit;
    for (final raw in instances) {
      final base = normalize(raw);
      if (base == null) continue;
      final b = base.toLowerCase();
      if (text == b || text.startsWith('$b/')) {
        // 有子路径的实例优先命中（`https://x.com/rsshub` 胜过 `https://x.com`）
        if (hit == null || b.length > hit.length) hit = base;
      }
    }
    return hit;
  }

  /// 订阅地址 → 路由。订阅自己记了实例地址时按前缀切最稳，
  /// 万一地址早就换过，退化到只取路径（路由部分本来就不含 host）。
  static String routeOfFeedUrl(String url, String? base) {
    if (base != null) {
      final b = stripSlash(base);
      if (url == b) return '/';
      if (url.startsWith('$b/')) return _normalizeRoute(url.substring(b.length));
    }
    final u = Uri.tryParse(url);
    if (u == null) return _normalizeRoute(url);
    return _normalizeRoute(u.hasQuery ? '${u.path}?${u.query}' : u.path);
  }

  /// 路由 → 完整地址
  static String join(String base, String route) {
    final b = stripSlash(base);
    final r = _normalizeRoute(route);
    return r == '/' ? b : '$b$r';
  }

  /// 把一段疑似路由的文本收拾干净；不像路由就返回 null
  static String? _asRoute(String raw) {
    var s = raw.trim();
    if (s.isEmpty || s.contains('://')) return null;
    if (s.contains(RegExp(r'\s'))) return null;
    if (!s.contains('/')) return null; // 至少得有 namespace + 一段
    if (!s.startsWith('/')) s = '/$s';
    final route = _normalizeRoute(s);
    return route == '/' ? null : route;
  }

  static String _normalizeRoute(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return '/';
    if (!s.startsWith('/')) s = '/$s';
    // 只去掉路径尾部的斜杠，query 里的 `a=b/` 不能动
    final q = s.indexOf('?');
    if (q < 0) {
      while (s.length > 1 && s.endsWith('/')) {
        s = s.substring(0, s.length - 1);
      }
      return s;
    }
    var path = s.substring(0, q);
    while (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    return '$path${s.substring(q)}';
  }
}
