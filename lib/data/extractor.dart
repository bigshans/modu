import 'dart:convert';

import 'package:http/http.dart' as http;

import '../services/net.dart';
import '../services/pow.dart';
import 'feed_parser.dart';
import 'site_extractors.dart';
import 'readability.dart';

/// 抓取失败的原因分类：决定了 UI 该怎么提示——被屏蔽重试没用，网络错误才值得重试
enum FetchFailure { blocked, notFound, rateLimited, server, network, unsupported, invalid }

extension FetchFailureKind on FetchFailure {
  /// 重试有意义吗（被屏蔽/404 再试也是一样的结果）
  bool get retryable =>
      this == FetchFailure.network ||
      this == FetchFailure.server ||
      this == FetchFailure.rateLimited;
}

class FetchException implements Exception {
  FetchException(this.message, {this.failure = FetchFailure.network, this.statusCode});
  final String message;
  final FetchFailure failure;
  final int? statusCode;

  /// 重试有意义吗
  bool get retryable => failure.retryable;

  @override
  String toString() => message;
}

/// 抓网页 + 提正文。抓取失败时保留原文链接，不阻断阅读（UI 可退回到浏览器打开）。
class ArticleFetcher {
  ArticleFetcher._();

  static Future<String> fetchHtml(String url, {ProxyMode mode = ProxyMode.auto}) async {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme) {
      throw FetchException('链接无效', failure: FetchFailure.invalid);
    }

    // 代理和直连各试一次：反爬站点有时只认其中一条路。
    // 订阅单独指定了 proxy/direct 时只走那一条（attemptsFor 返回 1）。
    Object? lastError;
    final attempts = Net.hasProxy ? Net.attemptsFor(mode) : 1;
    for (var attempt = 0; attempt < attempts; attempt++) {
      try {
        return await _fetchOnce(uri, useProxy: Net.routeFor(attempt, mode: mode));
      } catch (e) {
        lastError = e;
        if (e is FetchException && e.statusCode != null) rethrow; // HTTP 层面已经拿到响应
        if (!Net.isNetworkError(e)) rethrow;
      }
    }
    if (lastError is FetchException) throw lastError;
    throw FetchException(
      '连不上：${'$lastError'.split('\n').first}',
      failure: FetchFailure.network,
    );
  }

  static Future<String> _fetchOnce(Uri uri, {required bool useProxy}) async {
    final res = await Net.clientFor(useProxy: useProxy)
        .get(uri, headers: _pageHeaders)
        .timeout(const Duration(seconds: 25));

    final code = res.statusCode;
    if (code >= 400) throw _statusFailure(code);

    final ct = (res.headers['content-type'] ?? '').toLowerCase();
    if (ct.contains('application/pdf')) {
      throw FetchException('这是个 PDF，暂不支持正文抓取', failure: FetchFailure.unsupported);
    }

    final body = _decode(res);
    // 挑战页：解题后重取一次
    if (looksLikeBotChallenge(body)) {
      final solved = await PowGate.solve(Net.clientFor(useProxy: useProxy), uri);
      if (solved) {
        final retry = await Net.clientFor(useProxy: useProxy)
            .get(uri, headers: _pageHeaders)
            .timeout(const Duration(seconds: 25));
        if (retry.statusCode < 400) return _decode(retry);
      }
      throw FetchException(
        '站点要求人机验证，自动验证没通过，请在浏览器里打开一次',
        failure: FetchFailure.blocked,
      );
    }
    return body;
  }

  static FetchException _statusFailure(int code) => httpFailure(code);

  /// 把 HTTP 状态码翻译成人能看懂的话，顺带决定要不要给「重试」
  static FetchException httpFailure(int code) {
    switch (code) {
      case 401:
      case 403:
        return FetchException(
          '站点拒绝了抓取请求（HTTP $code），多半开了反爬或需要登录',
          failure: FetchFailure.blocked,
          statusCode: code,
        );
      case 404:
      case 410:
        return FetchException('原文已经不在了（HTTP $code）',
            failure: FetchFailure.notFound, statusCode: code);
      case 429:
        return FetchException('请求太频繁（HTTP 429），等一会儿再试',
            failure: FetchFailure.rateLimited, statusCode: code);
      default:
        if (code >= 500) {
          return FetchException('站点服务器出错（HTTP $code）',
              failure: FetchFailure.server, statusCode: code);
        }
        return FetchException('抓取失败（HTTP $code）', statusCode: code);
    }
  }

  /// 测试用：换掉真正的网页抓取
  static Future<ExtractedArticle> Function(String url, {ProxyMode mode})? debugFetch;

  static Future<ExtractedArticle> fetchAndExtract(String url, {ProxyMode mode = ProxyMode.auto}) async {
    final override = debugFetch;
    if (override != null) return override(url, mode: mode);
    final uri = Uri.tryParse(url);
    if (uri != null) {
      try {
        final site = await fetchSiteSpecificArticle(uri, mode: mode);
        if (site != null && site.blocks.isNotEmpty) return site;
      } catch (_) {
        // 站点接口失败就退回通用抓取，也许页面本身能直接解析
      }
    }
    final html = await fetchHtml(url, mode: mode);
    final article = extractReadable(html, url: url);
    if (article.blocks.isEmpty) {
      throw FetchException('没能从页面里提取出正文', failure: FetchFailure.unsupported);
    }
    return article;
  }

  static const _pageHeaders = {
    'User-Agent': kUserAgent,
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
    'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
  };

  static String _decode(http.Response res) {
    final ct = res.headers['content-type'] ?? '';
    final m = RegExp(r'charset=([\w-]+)', caseSensitive: false).firstMatch(ct);
    final charset = m?.group(1)?.toLowerCase();
    // http 包在没有 charset 时按 latin1 解码；中文站点几乎都是 utf-8
    if (charset == null || charset == 'utf-8' || charset == 'utf8') {
      return utf8.decode(res.bodyBytes, allowMalformed: true);
    }
    try {
      return utf8.decode(res.bodyBytes);
    } catch (_) {
      return latin1.decode(res.bodyBytes);
    }
  }
}

/// HTML 转纯文本：列表摘要、判断全文/摘要都用它
String plainTextOf(String? html) {
  if (html == null || html.isEmpty) return '';
  return html
      .replaceAll(RegExp(r'<(script|style)[^>]*>.*?</\1>', dotAll: true, caseSensitive: false), ' ')
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

/// HTML 的纯文本长度（去掉标签和空白），用来判断 feed 到底给了全文还是摘要
int plainTextLength(String? html) => plainTextOf(html).length;

/// feed 自带的内容够不够当正文用。
///
/// 判断依据（按顺序）：
/// 1. 太短（<400 字）就当摘要
/// 2. 带「阅读全文 / Read more」之类的截断标记，也算摘要
/// 3. feed 只发布一个字段时（content 和 summary 内容一致且够长），
///    这就是发布者给的全部，算全文
/// 4. 其余情况要求明显长于摘要（很多站点的 content:encoded 塞的其实是摘要）
bool feedContentIsFullArticle(String? contentHtml, String? summaryHtml) {
  final content = plainTextLength(contentHtml);
  if (content < 400) return false;
  if (_looksTruncated(contentHtml)) return false;

  final summary = plainTextLength(summaryHtml);
  if (summary < 100) return true;

  // content 和 summary 是同一份内容：发布者只给了一个字段
  final sameField = (content - summary).abs() <= (content * 0.1).ceil();
  if (sameField && content >= 600) return true;

  return content >= summary * 1.5;
}

/// 摘要被截断时常见的尾巴
bool _looksTruncated(String? html) {
  if (html == null) return false;
  return RegExp(r'阅读全文|查看全文|阅读原文|Read more|Continue reading|点击阅读全文',
          caseSensitive: false)
      .hasMatch(html);
}
