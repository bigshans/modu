import 'dart:async';
import 'dart:typed_data';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// 全局 HTTP 客户端工厂。
///
/// 这台机器上 Google 直连不通，必须走本地代理，所以代理不能写死，
/// 要能在设置里改。所有出网请求都从这里拿 client，改代理后自动重建。
class Net {
  Net._();

  static String? _proxy;
  static http.Client? _proxied;
  static http.Client? _direct;
  static String? _ua;

  static bool get hasProxy => _proxy != null && _proxy!.isNotEmpty;

  /// 第 n 次尝试走哪条路。
  /// - auto：配了代理就交替（代理 → 直连 → 代理），国内网络下最实用
  /// - proxy / direct：订阅单独指定，不再换路
  static bool routeFor(int attempt, {ProxyMode mode = ProxyMode.auto}) => switch (mode) {
    ProxyMode.proxy => true,
    ProxyMode.direct => false,
    ProxyMode.auto => !hasProxy ? false : attempt.isEven,
  };

  /// 还能换几次路
  static int attemptsFor(ProxyMode mode) => switch (mode) {
    ProxyMode.auto => hasProxy ? 3 : 1,
    _ => 1,
  };

  static String? get proxy => _proxy;

  /// 解析用户填的代理。
  ///
  /// dart:io 的 findProxy 只认 `PROXY host:port` / `DIRECT` 两种格式
  /// （SDK 里 _ProxyConfiguration 写死的），所以这里：
  /// - 把 `http://` `https://` 前缀去掉（不加前缀，反而要去掉）
  /// - `socks5://` 直接报错——dart:io 不支持 SOCKS，硬填也走不通
  /// - 校验 host:port，支持 `user:pass@host:port`
  static ({String? value, String? error}) parseProxy(String? raw) {
    final text = (raw ?? '').trim();
    if (text.isEmpty) return (value: null, error: null);

    if (RegExp(r'^socks', caseSensitive: false).hasMatch(text)) {
      return (
        value: null,
        error: '只支持 HTTP 代理；dart:io 不支持 SOCKS，请填 HTTP 端口（如 Clash 的混合端口）',
      );
    }

    final stripped = text.replaceFirst(RegExp(r'^[a-zA-Z]+://'), '');
    // host:port，可选 user:pass@ 前缀
    final ok = RegExp(r'^(?:[^@/\s]+@)?(?:\[[0-9a-fA-F:]+\]|[^:/\s]+):\d{1,5}$')
        .hasMatch(stripped);
    if (!ok) {
      return (value: null, error: '格式应为 host:port，例如 127.0.0.1:1080');
    }
    return (value: stripped, error: null);
  }

  /// 接受 `127.0.0.1:1080`、`http://127.0.0.1:1080` 两种写法
  static void setProxy(String? raw) {
    final next = parseProxy(raw).value;
    if (next == _proxy) return;
    _proxy = next;
    _resetClients();
  }

  static void _resetClients() {
    _proxied?.close();
    _direct?.close();
    _proxied = null;
    _direct = null;
  }

  static void setUserAgent(String ua) {
    if (_ua == ua) return;
    _ua = ua;
    _resetClients();
  }

  /// 按配置拿 client（有代理就走代理）
  static http.Client get client => clientFor(useProxy: hasProxy);

  static http.Client clientFor({required bool useProxy}) {
    if (!useProxy) return _direct ??= CookieClient(IOClient(_build(null)));
    return _proxied ??= CookieClient(IOClient(_build(_proxy)));
  }

  static HttpClient _build(String? proxy) {
    final io = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..autoUncompress = true
      ..userAgent = _ua ?? kUserAgent;
    // 必须显式指定：HttpOverrides 会带上全局代理，直连 client 得覆盖回 DIRECT
    if (proxy != null && proxy.isNotEmpty) {
      io.findProxy = (_) => 'PROXY $proxy';
    } else {
      io.findProxy = (_) => 'DIRECT';
    }
    return io;
  }

  /// 普通 JSON/API 请求也支持「代理失败自动退回直连」：
  /// 手机上常见代理设置是上次留下的本地端口（比如 127.0.0.1:xxxx），
  /// 实际没开代理/VPN 时直连明明能用，却会报 Connection refused。
  /// 本地地址（Ollama 等）永远不走代理。
  static Future<T> withFallback<T>(
    Future<T> Function(http.Client client) run, {
    Uri? uri,
    ProxyMode mode = ProxyMode.auto,
  }) async {
    final host = uri?.host.toLowerCase() ?? '';
    final local =
        host == 'localhost' || host == '127.0.0.1' || host == '::1' || host == '[::1]';
    if (local || !hasProxy) {
      return run(clientFor(useProxy: false));
    }
    Object? lastError;
    final attempts = attemptsFor(mode);
    for (var i = 0; i < attempts; i++) {
      try {
        return await run(clientFor(useProxy: routeFor(i, mode: mode)));
      } catch (e) {
        lastError = e;
        if (!isNetworkError(e)) rethrow;
      }
    }
    throw lastError!;
  }

  /// 取二进制（图片用）。和抓订阅一样会换路：
  /// 配了代理时先走代理，网络层失败再试直连。
  /// 图片以前走全局 HttpOverrides，只能死走配置的那条路，
  /// 结果国内图床（如 beekka）被代理拖死。
  static Future<Uint8List> fetchBytes(
    Uri uri, {
    Map<String, String>? headers,
    ProxyMode mode = ProxyMode.auto,
  }) async {
    Object? lastError;
    final attempts = hasProxy ? attemptsFor(mode) : 1;
    for (var i = 0; i < attempts; i++) {
      try {
        final res = await clientFor(useProxy: routeFor(i, mode: mode))
            .get(uri, headers: headers)
            .timeout(const Duration(seconds: 20));
        if (res.statusCode != 200) {
          throw HttpException('HTTP ${res.statusCode}', uri: uri);
        }
        return res.bodyBytes;
      } catch (e) {
        lastError = e;
        if (!isNetworkError(e)) rethrow;
      }
    }
    throw lastError ?? HttpException('加载失败', uri: uri);
  }

  /// 只对网络层错误换路重试；HTTP 状态码错误换路也没用，直接抛
  static bool isNetworkError(Object e) {
    if (e is SocketException || e is HandshakeException || e is TimeoutException) return true;
    final text = '$e';
    return text.contains('ClientException') ||
        text.contains('timed out') ||
        text.contains('HandshakeException') ||
        text.contains('SocketException');
  }
}

/// 带 cookie 罐的 http client。
///
/// dart:io 的 HttpClient 不会记 cookie，而不少「人机验证」正是靠一个
/// Set-Cookie 放行后续请求（比如 theregister 的 LabPowToken），
/// 所以这里补一个最小可用的自动存取。
class CookieClient extends http.BaseClient {
  CookieClient(this._inner);

  final http.Client _inner;
  /// host -> {name: value}
  final Map<String, Map<String, String>> _jar = {};

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final host = request.url.host;

    // 同一域名及父域的 cookie 都带上
    final cookies = <String>[];
    _jar.forEach((domain, jar) {
      if (host == domain || host.endsWith('.$domain')) {
        jar.forEach((k, v) => cookies.add('$k=$v'));
      }
    });
    if (cookies.isNotEmpty) request.headers['cookie'] = cookies.join('; ');

    final response = await _inner.send(request);

    final raw = response.headers['set-cookie'];
    if (raw != null && raw.isNotEmpty) {
      for (final part in _splitCookies(raw)) {
        final segments = part.split(';');
        final pair = segments.first;
        final eq = pair.indexOf('=');
        if (eq <= 0) continue;
        final name = pair.substring(0, eq).trim();
        final value = pair.substring(eq + 1).trim();
        var domain = host;
        for (final seg in segments.skip(1)) {
          final s = seg.trim();
          if (s.toLowerCase().startsWith('domain=')) {
            domain = s.substring(7).replaceFirst(RegExp(r'^\.'), '').toLowerCase();
          }
        }
        _jar.putIfAbsent(domain, () => {})[name] = value;
      }
    }
    return response;
  }

  /// set-cookie 头在 package:http 里可能被逗号拼在一起，
  /// 但 Expires=Wed, 21 Oct ... 里也有逗号，所以只在「后面紧跟 name=」时切。
  static List<String> _splitCookies(String raw) {
    final parts = <String>[];
    final re = RegExp(r',(?=\s*[A-Za-z0-9_\-]+=)');
    for (final p in raw.split(re)) {
      if (p.trim().isNotEmpty) parts.add(p.trim());
    }
    return parts;
  }

  @override
  void close() {
    _inner.close();
  }
}

/// 单个订阅的代理策略
enum ProxyMode {
  auto('自动', '跟随全局设置，失败时自动换路'),
  proxy('走代理', '强制走代理，不再尝试直连'),
  direct('直连', '强制直连，不经过代理');

  const ProxyMode(this.label, this.hint);
  final String label;
  final String hint;

  static ProxyMode fromName(String? name) =>
      ProxyMode.values.firstWhere((m) => m.name == name, orElse: () => ProxyMode.auto);
}

/// 接管全局 HttpClient，让 Image.network 这类直接走 dart:io 的请求
/// 也能吃到代理和浏览器 UA（很多图床不认 Dart 的 UA，还会校验 Referer）。
///
/// 注意必须用 super.createHttpClient 拿真正的实现，否则会递归回自己。
class NetHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final io = super.createHttpClient(context)
      ..connectionTimeout = const Duration(seconds: 20)
      ..autoUncompress = true
      ..userAgent = Net._ua ?? kUserAgent;

    final p = Net.proxy;
    if (p != null && p.isNotEmpty) {
      io.findProxy = (_) => 'PROXY $p';
    }
    return io;
  }
}

const kUserAgent =
    'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/124.0.0.0 Safari/537.36';
