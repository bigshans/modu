import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../data/db.dart';
import 'diag.dart';
import 'feed_identity.dart';
import 'lan_payload.dart';
import 'opml.dart';

/// 局域网同步：本机起一个临时 HTTP 服务，把订阅导成 OPML 挂在带随机口令的地址上，
/// 另一台设备扫码/输入地址就能拉过去。
///
/// 谁连上来，谁就从对方那份里挑要收的；同时把自己的清单 POST 到对方的
/// `/offer/<口令>`，让对方也弹一次挑选页。两边各挑各的，没有「推给对方」这种选项。
///
/// 只在同一局域网有效；服务随页面关闭而停止，不做常驻。
/// 一台连上来的设备递过来的清单（订阅 + 文章）
class LanOffer {
  const LanOffer({
    required this.address,
    required this.feeds,
    this.shareUrl,
    this.settings = const {},
  });

  /// 对方的 IP（同一局域网里够区分了）
  final String address;
  final List<LanFeed> feeds;

  /// 对方分享过来的设置项
  final Map<String, String> settings;

  /// 对方自己的分享地址（有的话，断开会通知回去）
  final String? shareUrl;

  /// 只有订阅、不要文章时的旧视图
  List<OpmlEntry> get entries => [for (final f in feeds) f.entry];

  int get articleCount => feeds.fold(0, (n, f) => n + f.articles.length);
}

class LanSyncServer {
  LanSyncServer(this.db, {this.onOffer, this.onDisconnect});

  final Db db;

  /// 对方连上来、把他的订阅清单递过来时回调。
  /// 这里**不写库也不弹窗**：收哪些由本机用户自己点设备再决定。
  final void Function(LanOffer offer)? onOffer;

  /// 对方主动断开：把对应的设备从列表里去掉
  final void Function(String address)? onDisconnect;

  /// 递清单时顺带带上自己的分享地址，对方才能反过来断开 / 再连
  static const shareHeader = 'x-modu-share';

  /// 请求体上限：清单 + 文章正文可能几 MB，再大就不对劲了
  static const maxBodyBytes = 64 * 1024 * 1024;

  HttpServer? _server;
  String _token = '';
  String? _url;

  bool get isRunning => _server != null;

  /// 展示给用户看的地址（带口令）
  String? get url => _url;
  String get code => _token;
  int? get port => _server?.port;

  Future<String> start() async {
    await stop();

    _token = _randomCode();
    // 0 = 让系统挑一个空闲端口，避免和别的程序抢
    final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    _server = server;
    server.listen(_handle, onError: (_) {});

    final ip = await _localIp();
    _url = 'http://$ip:${server.port}/$_token';
    return _url!;
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
    _url = null;
  }

  Future<void> _handle(HttpRequest request) async {
    final res = request.response;
    try {
      final path = request.uri.pathSegments;
      if (path.isEmpty || (path.length == 1 && path.first.isEmpty)) {
        // 根路径给个说明，方便用浏览器打开时知道该干嘛
        res
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.html
          ..write('<html><body style="font-family:system-ui;padding:2rem">'
              '<h3>modu 局域网同步</h3>'
              '<p>请用另一台设备扫描二维码，或访问带口令的地址。</p>'
              '</body></html>');
        await res.close();
        return;
      }

      // 对方连上来时把他的清单递过来，列到「已连接设备」里
      if (path.length == 2 && path.first == 'offer') {
        await _handleOffer(request, path.last);
        return;
      }
      // 连通性检测：只回一个小 JSON，不导清单
      if (path.length == 2 && path.first == 'ping') {
        if (path.last != _token) {
          res.statusCode = HttpStatus.forbidden;
        } else {
          res
            ..statusCode = HttpStatus.ok
            ..headers.contentType = ContentType.json
            ..write('{"ok":true}');
        }
        await res.close();
        return;
      }
      // 对方把手头的连接关掉了，本机也把它去掉
      if (path.length == 2 && path.first == 'disconnect') {
        await _handleDisconnect(request, path.last);
        return;
      }

      if (path.last != _token) {
        res.statusCode = HttpStatus.forbidden;
        await res.close();
        return;
      }

      // 每次现取：分享页开着的时候本机订阅和文章还在变
      final wantsJson =
          request.headers.value(HttpHeaders.acceptHeader)?.contains('application/json') ?? false;
      if (wantsJson) {
        final bundle = LanBundle.fromDb(db);
        res
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType.json
          ..add(utf8.encode(bundle.encode()));
      } else {
        // 老版本只认 OPML：不带 JSON 的 Accept 时保持原样
        final opml = exportOpml(db.feeds());
        res
          ..statusCode = HttpStatus.ok
          ..headers.contentType = ContentType('text', 'x-opml', charset: 'utf-8')
          ..headers.set('Content-Disposition', 'attachment; filename="modu-subscriptions.opml"')
          ..add(utf8.encode(opml));
      }
      await res.close();
    } catch (e) {
      Diag.log('[lan] 处理请求失败：$e');
      try {
        res.statusCode = HttpStatus.internalServerError;
        await res.close();
      } catch (_) {}
    }
  }

  Future<void> _handleOffer(HttpRequest request, String token) async {
    final res = request.response;
    if (token != _token) {
      res.statusCode = HttpStatus.forbidden;
      await res.close();
      return;
    }
    if (request.method != 'POST') {
      res.statusCode = HttpStatus.methodNotAllowed;
      await res.close();
      return;
    }

    final body = await _readBody(request);
    if (body == null) {
      res.statusCode = HttpStatus.requestEntityTooLarge;
      await res.close();
      return;
    }

    // 新版本发 JSON（带文章），老版本发 OPML
    final LanBundle bundle;
    try {
      bundle = LanBundle.decode(decodeOpmlBytes(body));
    } catch (_) {
      res.statusCode = HttpStatus.badRequest;
      await res.close();
      return;
    }

    final address = request.connectionInfo?.remoteAddress.address ?? '未知设备';
    final rawShare = request.headers.value(shareHeader);
    final shareUrl = (rawShare == null || rawShare.trim().isEmpty)
        ? null
        : normalizeUrl(rawShare);
    try {
      onOffer?.call(LanOffer(
        address: address,
        feeds: bundle.feeds,
        shareUrl: shareUrl,
        settings: bundle.settings,
      ));
    } catch (e) {
      Diag.log('[lan] 收到清单回调失败：$e');
    }
    res
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'received': bundle.feeds.length, 'articles': bundle.articleCount}));
    await res.close();
  }

  Future<void> _handleDisconnect(HttpRequest request, String token) async {
    final res = request.response;
    if (token != _token) {
      res.statusCode = HttpStatus.forbidden;
      await res.close();
      return;
    }
    if (request.method != 'POST') {
      res.statusCode = HttpStatus.methodNotAllowed;
      await res.close();
      return;
    }
    final address = request.connectionInfo?.remoteAddress.address ?? '未知设备';
    try {
      onDisconnect?.call(address);
    } catch (e) {
      Diag.log('[lan] 断开回调失败：$e');
    }
    res
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'disconnected': true}));
    await res.close();
  }

  /// 读请求体，超过上限就返回 null（别把内存撑爆）
  static Future<List<int>?> _readBody(HttpRequest request) async {
    final bytes = <int>[];
    await for (final chunk in request) {
      bytes.addAll(chunk);
      if (bytes.length > maxBodyBytes) return null;
    }
    return bytes;
  }

  /// 拿到本机的局域网 IPv4
  static Future<String> _localIp() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
        includeLinkLocal: false,
      );
      final picked = pickLanIp([
        for (final i in interfaces)
          (name: i.name, addresses: [for (final a in i.addresses) a.address]),
      ]);
      if (picked != null) return picked;
    } catch (_) {}
    return '127.0.0.1';
  }

  /// 从网卡列表里挑一个另一台设备最可能连得上的 IPv4。
  ///
  /// 不能简单取第一个内网地址：桌面上的 docker0 / veth / 虚拟机网桥、
  /// VPN 的 tun，安卓开着流量时的 rmnet 都可能排在真实 WiFi / 有线网卡前面，
  /// 挑错了二维码里的地址就是另一台设备永远连不上的那种。
  @visibleForTesting
  static String? pickLanIp(
    List<({String name, List<String> addresses})> interfaces,
  ) {
    var bestScore = -1 << 30;
    String? best;
    for (final iface in interfaces) {
      final name = iface.name.toLowerCase();
      final virtual = _virtualInterfacePrefixes.any(name.startsWith);
      final physical = _physicalInterfacePrefixes.any(name.startsWith);
      // 同一个网卡上可能有多个地址，逐个打分，选全局最优
      for (final raw in iface.addresses) {
        final ip = raw.trim();
        if (ip.isEmpty || ip.startsWith('127.') || ip.startsWith('169.254.')) {
          continue;
        }
        if (!RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(ip)) continue;
        var score = 0;
        if (ip.startsWith('192.168.')) {
          score += 400;
        } else if (ip.startsWith('10.')) {
          score += 300;
        } else if (RegExp(r'^172\.(1[6-9]|2\d|3[01])\.').hasMatch(ip)) {
          score += 200;
        } else if (ip.startsWith('100.')) {
          // CGNAT 段：蜂窝网络 / Tailscale，局域网未必可达
          score += 50;
        } else {
          score += 100;
        }
        if (physical) score += 300;
        if (virtual) score -= 1000;
        if (score > bestScore) {
          bestScore = score;
          best = ip;
        }
      }
    }
    return best;
  }

  /// 真实 WiFi / 有线网卡常见的命名
  static const _physicalInterfacePrefixes = ['wl', 'wifi', 'eth', 'en'];

  /// 容器 / 虚拟机 / VPN / 蜂窝网卡，名字命中就压到最低优先级
  static const _virtualInterfacePrefixes = [
    'lo',
    'docker',
    'veth',
    'br-',
    'virbr',
    'vmnet',
    'vmware',
    'vboxnet',
    'virtualbox',
    'vethernet',
    'zerotier',
    'tun',
    'tap',
    'wg',
    'tailscale',
    'utun',
    'zt',
    'rmnet',
    'ccmni',
    'pdp',
    'dummy',
    'meta',
    'mihomo',
    'clash',
    'wintun',
  ];

  /// 补全用户粘贴的地址。`192.168.1.5:8080/abc123` 这种没写协议的要整段补 http://，
  /// 以前只取了 `host:port` 部分，口令被丢掉，导入必然 403。
  static String normalizeUrl(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return text;
    if (text.contains('://')) return text;
    return 'http://$text';
  }

  static String _randomCode() {
    const chars = 'abcdefghjkmnpqrstuvwxyz23456789';
    final rand = Random.secure();
    return List.generate(6, (_) => chars[rand.nextInt(chars.length)]).join();
  }
}

/// 界面调用的入口。做成可替换的类，测试里能塞假数据，不必真起 HTTP。
class LanSyncApi {
  const LanSyncApi();

  Future<LanBundle> fetchBundle(String url) => LanSyncClient.fetchBundle(url);

  Future<List<OpmlEntry>> fetchEntries(String url) => LanSyncClient.fetchEntries(url);

  /// 把自己的清单递给对方，让对方那边列出一台设备
  Future<void> offer(String url, Db db, {String? shareUrl}) =>
      LanSyncClient.offer(url, db, shareUrl: shareUrl);

  /// 通知对方断开
  Future<void> disconnect(String url) => LanSyncClient.disconnect(url);

  /// 测一下这台设备现在还通不通
  Future<({bool ok, int ms})> ping(String url) => LanSyncClient.ping(url);

  /// 只合并订阅
  ImportResult applySubscriptions(Db db, List<LanFeed> feeds) =>
      LanSyncClient.applySubscriptions(db, feeds);

  /// 合并正文 / 已读 / 收藏
  ({int added, int updated}) applyContent(Db db, List<LanFeed> feeds, LanContentPick pick) =>
      LanSyncClient.applyContent(db, feeds, pick);

  /// 只把勾中的设置写成对方的（返回实际改了几项）
  int applySettings(Db db, Map<String, String> settings) =>
      LanSyncClient.applySettings(db, settings);
}

/// 接收端动作：连上对方 → 看它有什么 → 挑要的收下；同时把自己的清单递给对方挑
class LanSyncClient {
  /// 清单 + 文章可能几 MB，手机上编码/传输都慢，给宽一点
  static const defaultTimeout = Duration(seconds: 30);

  /// 局域网连接必须绕过全局代理：main 里把全局 `HttpOverrides` 设成了
  /// NetHttpOverrides，直接 `HttpClient()` 会带上设置里的代理（比如 PC 上的
  /// `127.0.0.1:7890`）。代理转发不了 `192.168.x.x`，结果就是两台设备都显示
  /// 「连接失败」或者连上立刻被巡检摘掉。
  static HttpClient _newClient(Duration timeout) {
    final client = HttpClient()..connectionTimeout = timeout;
    client.findProxy = (_) => 'DIRECT';
    return client;
  }

  /// 连上对方，把它的清单（订阅 + 文章）拿回来（只是看，不动本机库）。
  /// 对方是老版本时会收到 OPML，这里自动降级成「只有订阅」。
  static Future<LanBundle> fetchBundle(
    String rawUrl, {
    Duration timeout = defaultTimeout,
  }) async {
    final uri = _parseUri(rawUrl);
    final client = _newClient(timeout);
    try {
      final body = await _request(
        client,
        uri,
        method: 'GET',
        timeout: timeout,
        accept: 'application/json, text/x-opml;q=0.9, */*;q=0.8',
      );
      return LanBundle.decode(utf8.decode(body, allowMalformed: true));
    } finally {
      client.close(force: true);
    }
  }

  /// 只要订阅清单的旧接口
  static Future<List<OpmlEntry>> fetchEntries(
    String rawUrl, {
    Duration timeout = defaultTimeout,
  }) async {
    final bundle = await fetchBundle(rawUrl, timeout: timeout);
    return [for (final f in bundle.feeds) f.entry];
  }

  /// 把自己的清单 POST 给对方，让对方那边列出一台设备。
  /// 这里只是「递过去」，写不写由对方的用户决定。
  static Future<void> offer(
    String rawUrl,
    Db db, {
    String? shareUrl,
    Duration timeout = defaultTimeout,
  }) async {
    final uri = _parseUri(rawUrl);
    final payload = utf8.encode(LanBundle.fromDb(db).encode());
    final client = _newClient(timeout);
    try {
      await _request(
        client,
        offerUrl(uri),
        method: 'POST',
        body: payload,
        timeout: timeout,
        contentType: ContentType.json,
        headers: {
          if (shareUrl != null && shareUrl.isNotEmpty)
            LanSyncServer.shareHeader: shareUrl,
        },
      );
    } finally {
      client.close(force: true);
    }
  }

  /// 测连通性：拉一次对方的清单，看多久、通不通
  static Future<({bool ok, int ms})> ping(
    String rawUrl, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final uri = Uri.tryParse(LanSyncServer.normalizeUrl(rawUrl));
    if (uri == null || uri.host.isEmpty) return (ok: false, ms: 0);
    final watch = Stopwatch()..start();
    final client = _newClient(timeout);
    try {
      try {
        // 轻量端点：5 秒一轮的巡检不该每次把对方的清单拉一遍
        await _request(client, pingUrl(uri), method: 'GET', timeout: timeout);
      } on Exception {
        // 老版本没有 /ping，退回拉清单
        await _request(client, uri, method: 'GET', timeout: timeout);
      }
      watch.stop();
      return (ok: true, ms: watch.elapsedMilliseconds);
    } catch (_) {
      watch.stop();
      return (ok: false, ms: watch.elapsedMilliseconds);
    } finally {
      client.close(force: true);
    }
  }

  /// `http://ip:port/token` → `http://ip:port/ping/token`
  static Uri pingUrl(Uri shareUrl) {
    final token = shareUrl.pathSegments.isEmpty ? '' : shareUrl.pathSegments.last;
    return shareUrl.replace(path: '/ping/$token', query: '');
  }

  /// 告诉对方「我把这台设备关掉了」，让对方那边也去掉（失败无所谓）
  static Future<void> disconnect(String rawUrl, {Duration timeout = defaultTimeout}) async {
    final uri = _parseUri(rawUrl);
    final client = _newClient(timeout);
    try {
      await _request(
        client,
        disconnectUrl(uri),
        method: 'POST',
        body: const <int>[],
        timeout: timeout,
      );
    } finally {
      client.close(force: true);
    }
  }

  /// 只把订阅合并进本机（订阅同步页）
  static ImportResult applySubscriptions(Db db, List<LanFeed> feeds) =>
      importOpmlEntries(db, [for (final f in feeds) f.entry], merge: true);

  /// 把对方勾选的设置写进本机；不认识的 key 忽略。返回实际变更数量。
  static int applySettings(Db db, Map<String, String> settings) {
    var changed = 0;
    for (final e in settings.entries) {
      final key = e.key;
      if (!isLanSyncSettingKey(key)) continue;
      if (db.setting(key) == e.value) continue;
      db.setSetting(key, e.value);
      changed++;
    }
    return changed;
  }

  /// 把文章合并进本机（内容同步页）。
  ///
  /// 正文只给勾选的订阅；收藏是单独的开关，对所有能对上的订阅生效；
  /// 已读状态总是合并。按 (订阅, guid) 去重，已有的只并状态、补空正文。
  static ({int added, int updated}) applyContent(
    Db db,
    List<LanFeed> feeds,
    LanContentPick pick,
  ) {
    // 整批放进一个事务：几百篇合进来时不用逐条提交，中途失败也不会留半截状态
    return db.transaction(() {
      var added = 0;
      var updated = 0;
      final local = db.feeds();
      for (final f in feeds) {
        if (f.articles.isEmpty) continue;
        final wantsContent = pick.contentUrls.contains(f.url);
        if (!wantsContent && !pick.starred) continue;
        final target = matchFeed(local, f.url);
        if (target == null) continue;
        for (final a in f.articles) {
          final r = db.mergeSyncedArticle(
            target.id,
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
            contentSource: a.contentSource,
            viewMode: a.viewMode,
            snippet: a.snippet,
            wordCount: a.wordCount,
            read: a.read,
            starred: a.starred,
            withContent: wantsContent,
            withRead: true,
            withStarred: pick.starred,
          );
          if (r == 1) added++;
          if (r == 2) updated++;
        }
      }
      return (added: added, updated: updated);
    });
  }

  /// 一步到位：拉全量、递过去、全部收下（脚本/测试用）
  static Future<LanImportResult> sync(
    String rawUrl,
    Db db, {
    Duration timeout = defaultTimeout,
  }) async {
    final bundle = await fetchBundle(rawUrl, timeout: timeout);
    await offer(rawUrl, db, timeout: timeout);
    final feeds = applySubscriptions(db, bundle.feeds);
    final content = applyContent(
      db,
      bundle.feeds,
      LanContentPick(contentUrls: {for (final f in bundle.feeds) f.url}),
    );
    return LanImportResult(
      feeds: feeds,
      articlesAdded: content.added,
      articlesUpdated: content.updated,
    );
  }

  static Uri _parseUri(String rawUrl) {
    final uri = Uri.tryParse(LanSyncServer.normalizeUrl(rawUrl));
    if (uri == null || uri.host.isEmpty) {
      throw Exception('地址无效');
    }
    return uri;
  }

  /// `http://ip:port/token` → `http://ip:port/disconnect/token`
  static Uri disconnectUrl(Uri shareUrl) {
    final token = shareUrl.pathSegments.isEmpty ? '' : shareUrl.pathSegments.last;
    return shareUrl.replace(path: '/disconnect/$token', query: '');
  }

  /// `http://ip:port/token` → `http://ip:port/offer/token`
  static Uri offerUrl(Uri shareUrl) {
    final token = shareUrl.pathSegments.isEmpty ? '' : shareUrl.pathSegments.last;
    return shareUrl.replace(path: '/offer/$token', query: '');
  }

  static Future<List<int>> _request(
    HttpClient client,
    Uri uri, {
    required String method,
    List<int>? body,
    required Duration timeout,
    Map<String, String>? headers,
    String accept = 'text/x-opml, application/xml, text/xml, */*',
    ContentType? contentType,
  }) async {
    final req = await client.openUrl(method, uri).timeout(timeout);
    req.headers.set('Accept', accept);
    headers?.forEach(req.headers.set);
    if (body != null) {
      req.headers.contentType =
          contentType ?? ContentType('text', 'x-opml', charset: 'utf-8');
      req.contentLength = body.length;
      req.add(body);
    }
    final res = await req.close().timeout(timeout);
    final bytes = await res.timeout(timeout).fold<List<int>>(<int>[], (a, b) => a..addAll(b));
    if (res.statusCode != HttpStatus.ok) {
      throw Exception('对方返回 HTTP ${res.statusCode}');
    }
    return bytes;
  }
}
