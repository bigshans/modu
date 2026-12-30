import '../data/models.dart';
import 'rsshub.dart';

/// 订阅的身份键：同一个源经常有好几种写法，比较时不能只看字符串。
///
/// 归一化规则（都是「同一个源」的常见差异，不会把不同的源并到一起）：
/// - 协议不参与比较：`http://` 和 `https://` 视为同一个（绝大多数站点会互相跳转）
/// - 主机名小写、去掉末尾的点、去掉 `www.` 前缀
/// - 去掉默认端口（80 / 443）
/// - 路径里的重复斜杠合并，末尾斜杠去掉（`/feed/` 和 `/feed` 一样）
/// - 丢掉 fragment；query 保留（`?format=rss` 这种可能是真的不同源）
String feedIdentity(String rawUrl) {
  final text = rawUrl.trim();
  if (text.isEmpty) return '';

  // 没写协议的按 https 处理，和添加订阅时的行为一致
  final withScheme = text.contains('://') ? text : 'https://$text';
  final uri = Uri.tryParse(withScheme);
  if (uri == null || uri.host.isEmpty) return withScheme.toLowerCase();

  var host = uri.host.toLowerCase();
  if (host.endsWith('.')) host = host.substring(0, host.length - 1);
  if (host.startsWith('www.')) host = host.substring(4);

  // http 的 80 和 https 的 443 都是默认端口，去掉后两种写法才能对上
  final port = (uri.hasPort && uri.port != 80 && uri.port != 443) ? ':${uri.port}' : '';

  var path = uri.path.replaceAll(RegExp(r'/+'), '/');
  if (path.length > 1 && path.endsWith('/')) path = path.substring(0, path.length - 1);
  if (path == '/') path = '';

  final query = uri.hasQuery ? '?${uri.query}' : '';
  return '$host$port$path$query';
}

/// 在本机订阅里找和 [url] 对应的一条。
///
/// 先按 [feedIdentity] 比地址；再给 RSSHub 订阅一次机会：同一个路由换了实例地址
/// 也还是同一个订阅（`https://rsshub.app/sspai/daily` 与 `https://my.hub/sspai/daily`）。
Feed? matchFeed(Iterable<Feed> feeds, String url) {
  final key = feedIdentity(url);
  if (key.isEmpty) return null;

  for (final f in feeds) {
    if (feedIdentity(f.url) == key) return f;
  }

  // RSSHub：只有在 url 能落到某个已知实例下时才按路由比，
  // 否则任何同路径的普通订阅都会被误判成同一个。
  final bases = {
    for (final f in feeds)
      if (f.rsshubBase != null && f.rsshubBase!.trim().isNotEmpty) f.rsshubBase!,
  };
  if (bases.isEmpty) return null;
  final base = RssHub.matchBase(url, bases.toList(growable: false));
  if (base == null) return null;
  final route = RssHub.routeOfFeedUrl(url, base);
  if (route == '/') return null;

  for (final f in feeds) {
    final b = f.rsshubBase;
    if (b == null || b.trim().isEmpty) continue;
    if (RssHub.routeOfFeedUrl(f.url, b) == route) return f;
  }
  return null;
}
