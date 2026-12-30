import 'dart:async';
import 'dart:io';

/// 用一个只监听 127.0.0.1 的临时 HTTP 页承载内嵌播放器。
///
/// 为什么需要：YouTube 的 `/embed/` 会校验 HTTP Referer，而 `file://`、
/// `about:blank`、`data:` 页面的 Origin/Referer 是 null，会报 Error 153；
/// 当前 `webkit_webview` 宿主也没有设置请求头的 API。本地 http 页面能带上
/// 合法 Referer/Origin，且只服务这一页、关闭播放器即销毁。
class MediaPageServer {
  MediaPageServer._(this._server, this.html);

  final HttpServer _server;
  final String html;

  Uri get uri => Uri.parse('http://127.0.0.1:${_server.port}/');

  static Future<MediaPageServer> serve(String html) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final page = MediaPageServer._(server, html);
    unawaited(page._listen());
    return page;
  }

  Future<void> _listen() async {
    try {
      await for (final req in _server) {
        try {
          req.response.headers.contentType =
              ContentType('text', 'html', charset: 'utf-8');
          req.response.write(html);
          await req.response.close();
        } catch (_) {}
      }
    } catch (_) {}
  }

  Future<void> close() async {
    try {
      await _server.close(force: true);
    } catch (_) {}
  }
}
