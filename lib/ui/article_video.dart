import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:url_launcher/url_launcher.dart';

import '../services/adaptive_image.dart';
import '../services/fullscreen_mode.dart';
import '../services/media_guard.dart';
import '../services/net.dart';
import '../theme.dart';
import 'media_page_server.dart';
import 'motion.dart';
import 'webview_host.dart';
import 'webview_js.dart';

/// 阅读页里的视频/音频/iframe 播放器。
///
/// 点击后直接在卡片里创建一个内嵌 WebView 播放（不跳系统浏览器），
/// 右上角关闭按钮或离开页面就会销毁播放器、停止声音。
class ArticleVideo extends StatefulWidget {
  const ArticleVideo({
    super.key,
    required this.html,
    required this.onOpen,
    this.referer,
  });

  final String html;
  final void Function(String url, {required bool embedded}) onOpen;
  final String? referer;

  @override
  State<ArticleVideo> createState() => _ArticleVideoState();
}

class _ArticleVideoState extends State<ArticleVideo> {
  WebViewHost? _host;
  MediaPageServer? _server;
  int? _guardId;
  bool _starting = false;
  String? _error;
  _MediaInfo? _info;
  bool _hovered = false;

  /// 预览卡片在播放器上淡出中。原生 WebView 不套 Opacity（iOS 平台视图下不可靠），
  /// 所以反过来：播放器直接不透明显示，上面盖一层预览卡片淡出，得到真交叉淡入。
  bool _previewFadingOut = false;

  /// 正在全屏播放。Android 全屏时原生视频视图会单独给出（[_fullscreenContent]
  /// 非空）；桌面平台把同一个 WebView 放进全屏页。
  bool _fullscreen = false;
  Widget? _fullscreenContent;
  Route<void>? _fullscreenRoute;

  void _setHovered(bool value) {
    if (_hovered == value) return;
    setState(() => _hovered = value);
  }

  @override
  void initState() {
    super.initState();
    _info = _parseMedia(widget.html);
  }

  @override
  void dispose() {
    unawaited(_stopPlayback());
    super.dispose();
  }

  Future<void> _play() async {
    final info = _info;
    if (info == null || _starting || _host != null) return;
    if (_error != null) {
      // 内嵌播放器起不来时退回浏览器，至少还能看
      widget.onOpen(info.url, embedded: info.tag == 'iframe');
      return;
    }
    setState(() {
      _starting = true;
      _error = null;
    });
    WebViewHost? created;
    try {
      created = await createWebViewHost(
        onPageStarted: (_) {},
        onPageFinished: (_) {},
        onError: (message) {
          if (mounted) setState(() => _error = message);
        },
        allowAutoplay: true,
        allowNavigation: (url) {
          final uri = Uri.tryParse(url);
          final scheme = uri?.scheme;
          if (scheme == 'http' ||
              scheme == 'https' ||
              scheme == 'about' ||
              scheme == 'file' ||
              scheme == 'data') {
            return true;
          }
          if (uri != null) launchUrl(uri, mode: LaunchMode.externalApplication);
          return false;
        },
      );
      if (!mounted) {
        await created.dispose();
        return;
      }
      _host = created;
      final host = created;
      created.setFullscreenCallbacks(
        onEnter: (content) => unawaited(_enterFullscreen(host, content)),
        onExit: () => unawaited(_leaveFullscreen()),
      );
      if (Platform.isLinux) {
        created.setOnWebMessage((message) {
          if (message == 'modu-fullscreen') _togglePageFullscreen(host);
        });
      }
      _guardId = MediaGuard.register(
        pause: () => host.runJavaScript(buildPauseMediaJs()),
        resume: () => host.runJavaScript(buildResumePausedMediaJs()),
      );
      // 用本机临时 HTTP 页承载播放器：file:// / about:blank 的 Origin 是 null，
      // YouTube 会报 Error 153（缺少合法 Referer）；本地 http 源能正常带 Referer/Origin
      final page = await MediaPageServer.serve(buildMediaDocument(widget.html));
      _server = page;
      await host.load(page.uri);
      if (!mounted) return;
      setState(() {
        _starting = false;
        _hovered = false;
        _previewFadingOut = true;
      });
    } catch (e) {
      // 启动失败也要把已建的临时服务 / WebView 收干净
      await _stopPlayback();
      if (!mounted) return;
      setState(() {
        _starting = false;
        _error = '内嵌播放器启动失败，点一下用浏览器打开：$e';
      });
    }
  }

  void _togglePageFullscreen(WebViewHost host) {
    if (!mounted || _host != host) return;
    if (_fullscreen) {
      unawaited(_requestExitFullscreen());
      return;
    }
    // Linux 不再走 WebKit 原生全屏，直接铺满自己的全屏页并让页面元素占满视口
    unawaited(host.setForcedFullscreen(true));
    unawaited(_enterFullscreen(host, null));
  }

  Future<void> _enterFullscreen(WebViewHost host, Widget? content) async {
    if (!mounted || _host != host || _fullscreen) return;
    // iOS/macOS 的 WKWebView 自己呈现系统全屏（原生视频 / 元素全屏），
    // 应用这边不用再套一层全屏页
    if (Platform.isIOS || Platform.isMacOS) return;
    enterAppFullscreenInBackground();
    setState(() {
      _fullscreen = true;
      _fullscreenContent = content;
    });
    if (content == null) {
      // 先让卡片让出 WebView 一帧，再把它放进全屏页，避免同一控制器同时挂两处
      await SchedulerBinding.instance.endOfFrame;
      if (!mounted || _host != host || !_fullscreen) return;
    }
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = PageRouteBuilder<void>(
      opaque: true,
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (routeContext, _, _) {
        final child = _fullscreenContent ?? host.buildView(routeContext);
        return _FullscreenMediaPage(
          showCloseButton: content == null,
          onExit: () => unawaited(_requestExitFullscreen()),
          child: child,
        );
      },
    );
    _fullscreenRoute = route;
    unawaited(navigator.push(route).whenComplete(() {
      if (identical(_fullscreenRoute, route)) _fullscreenRoute = null;
    }));
  }

  Future<void> _requestExitFullscreen() async {
    final host = _host;
    if (host != null) {
      var exited = false;
      try {
        exited = await host.exitFullscreen();
      } catch (_) {}
      if (exited) {
        // 等页面/原生回调退出全屏；事件万一没来，超时兜底关掉全屏页
        Future<void>.delayed(const Duration(milliseconds: 700), () {
          if (mounted && _fullscreen) unawaited(_leaveFullscreen());
        });
        return;
      }
    }
    await _leaveFullscreen();
  }

  /// 延迟到微任务里移除全屏页：dispose 阶段 Navigator 可能正处于锁定状态。
  void _removeFullscreenRoute(Route<void>? route) {
    if (route == null) return;
    final nav = route.navigator;
    if (nav == null || !route.isActive) return;
    Future<void>.microtask(() {
      if (route.isActive) nav.removeRoute(route);
    });
  }

  Future<void> _leaveFullscreen() async {
    if (!_fullscreen && _fullscreenRoute == null) return;
    final route = _fullscreenRoute;
    _fullscreenRoute = null;
    final hadContent = _fullscreenContent != null;
    _removeFullscreenRoute(route);
    if (Platform.isLinux) {
      // 还原 Linux 上被强制铺满的视频/元素样式
      final host = _host;
      if (host != null) unawaited(host.exitFullscreen());
    }
    exitAppFullscreenInBackground();
    if (!hadContent) {
      // 等全屏页卸载干净，再把 WebView 放回卡片
      await SchedulerBinding.instance.endOfFrame;
    }
    if (!mounted) return;
    setState(() {
      _fullscreen = false;
      _fullscreenContent = null;
    });
  }

  Future<void> _stopPlayback() async {
    final host = _host;
    _host = null;
    _previewFadingOut = false;
    _removeFullscreenRoute(_fullscreenRoute);
    _fullscreenRoute = null;
    if (_fullscreen) {
      _fullscreen = false;
      _fullscreenContent = null;
      exitAppFullscreenInBackground();
    }
    MediaGuard.unregister(_guardId);
    _guardId = null;
    final server = _server;
    _server = null;
    if (server != null) await server.close();
    if (host == null) return;
    try {
      await host
          .runJavaScript(buildPauseMediaJs())
          .timeout(const Duration(milliseconds: 400));
    } catch (_) {}
    try {
      await host.dispose();
    } catch (_) {}
  }

  Future<void> _close() async {
    await _stopPlayback();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    if (info == null) return const SizedBox.shrink();
    final p = AppColors.of(context);
    final isAudio = info.tag == 'audio';
    final isEmbed = info.tag == 'iframe';
    final isYoutube = isEmbed && info.url.contains(RegExp(r'youtube(?:-nocookie)?\.com|youtu\.be'));

    if (_host != null) {
      // Android 全屏时原生视频视图另挂在全屏页里，卡片里的 WebView 保持不动；
      // 桌面全屏时 WebView 已经挪到全屏页，卡片先留黑占位。
      final showPlayer = !_fullscreen || _fullscreenContent != null;
      final player = ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: showPlayer
            ? Stack(
                children: [
                  Positioned.fill(child: _host!.buildView(context)),
                  Positioned(
                    top: 6,
                    right: 6,
                    child: Material(
                      color: Colors.black.withValues(alpha: 0.58),
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: _close,
                        child: const Padding(
                          padding: EdgeInsets.all(6),
                          child: Icon(
                            Icons.close_rounded,
                            size: 18,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              )
            : const ColoredBox(color: Colors.black),
      );
      final sized = isAudio
          ? SizedBox(height: 96, width: double.infinity, child: player)
          : AspectRatio(aspectRatio: 16 / 9, child: player);
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Stack(
          children: [
            // 原生视图始终以 opacity 1 呈现，不包 Opacity
            sized,
            if (_previewFadingOut)
              Positioned.fill(
                child: IgnorePointer(
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 1, end: 0),
                    duration: Motion.row,
                    curve: Motion.ease,
                    onEnd: () {
                      if (mounted) setState(() => _previewFadingOut = false);
                    },
                    builder: (_, v, child) => Opacity(opacity: v, child: child),
                    child: _buildPreviewVisual(
                      p,
                      info,
                      isAudio: isAudio,
                      isEmbed: isEmbed,
                      isYoutube: isYoutube,
                      starting: true,
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    }

    final enabled = info.url.isNotEmpty;
    Widget card = Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: enabled ? _play : null,
        child: _buildPreviewVisual(
          p,
          info,
          isAudio: isAudio,
          isEmbed: isEmbed,
          isYoutube: isYoutube,
        ),
      ),
    );
    card = MouseRegion(
      // 禁用的卡片（没有播放地址）不给 hover / 按压反馈
      onEnter: enabled ? (_) => _setHovered(true) : null,
      onExit: enabled ? (_) => _setHovered(false) : null,
      child: enabled ? PressScale(scale: 0.985, child: card) : card,
    );
    final preview = isAudio
        ? card
        : AspectRatio(aspectRatio: 16 / 9, child: card);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: preview,
    );
  }

  Widget _buildPreviewVisual(
    AppPalette p,
    _MediaInfo info, {
    required bool isAudio,
    required bool isEmbed,
    required bool isYoutube,
    bool? starting,
  }) {
    final showStarting = starting ?? _starting;
    return AnimatedContainer(
      duration: Motion.hover,
      curve: Motion.colorEase,
      width: double.infinity,
      height: isAudio ? 76 : null,
      decoration: BoxDecoration(
        color: _hovered ? const Color(0xFF1E2026) : const Color(0xFF17181C),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: _hovered ? p.border : p.border.withValues(alpha: 0.7),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (!isAudio && info.poster != null && info.poster!.isNotEmpty)
            Positioned.fill(
              child: Image(
                image: AdaptiveImage(
                  info.poster!,
                  headers: {
                    'User-Agent': kUserAgent,
                    if (widget.referer != null && widget.referer!.isNotEmpty)
                      'Referer': widget.referer!,
                  },
                ),
                fit: BoxFit.cover,
                frameBuilder: (ctx, child, frame, wasSync) {
                  if (wasSync) return child;
                  return AnimatedOpacity(
                    opacity: frame == null ? 0 : 1,
                    duration: Motion.normal,
                    curve: Motion.ease,
                    child: child,
                  );
                },
                errorBuilder: (_, _, _) => const ColoredBox(color: Color(0xFF17181C)),
              ),
            ),
          if (!isAudio && info.poster != null && info.poster!.isNotEmpty)
            const Positioned.fill(child: ColoredBox(color: Color(0x55000000))),
          AnimatedSwitcher(
            duration: Motion.row,
            switchInCurve: Motion.ease,
            switchOutCurve: Motion.ease,
            child: showStarting
                ? const CircularProgressIndicator(
                    key: ValueKey('media-starting'),
                    strokeWidth: 2.4,
                    color: Colors.white,
                  )
                : Column(
                    key: const ValueKey('media-idle'),
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isAudio
                            ? Icons.audiotrack_rounded
                            : Icons.play_circle_fill_rounded,
                        size: isAudio ? 30 : 48,
                        color: Colors.white.withValues(alpha: 0.92),
                      ),
                      if (!isAudio) const SizedBox(height: 8),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Text(
                          _error ??
                              (isAudio
                                  ? '音频 · 点击播放'
                                  : (isYoutube
                                      ? 'YouTube 视频 · 点击播放'
                                      : (isEmbed ? '嵌入视频 · 点击播放' : '视频 · 点击播放'))),
                          maxLines: 2,
                          textAlign: TextAlign.center,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Colors.white.withValues(alpha: 0.9),
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

/// 全屏播放页：黑底铺满，返回键/关闭按钮走 [onExit]。
class _FullscreenMediaPage extends StatelessWidget {
  const _FullscreenMediaPage({
    required this.child,
    required this.onExit,
    required this.showCloseButton,
  });

  final Widget child;
  final VoidCallback onExit;
  final bool showCloseButton;

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) onExit();
      },
      child: Material(
        color: Colors.black,
        child: Stack(
          children: [
            Positioned.fill(child: child),
            if (showCloseButton)
              Positioned(
                top: 12,
                right: 12,
                child: Material(
                  color: Colors.black.withValues(alpha: 0.55),
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: onExit,
                    child: const Padding(
                      padding: EdgeInsets.all(8),
                      child: Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _MediaInfo {
  const _MediaInfo(this.tag, this.url, this.poster);
  final String tag;
  final String url;
  final String? poster;
}

_MediaInfo? _parseMedia(String html) {
  dom.DocumentFragment frag;
  try {
    frag = html_parser.parseFragment(html);
  } catch (_) {
    return null;
  }
  dom.Element? target;
  for (final el in frag.querySelectorAll('video, audio, iframe')) {
    target = el;
    break;
  }
  if (target == null) return null;
  final tag = target.localName ?? '';
  var url = (target.attributes['src'] ?? '').trim();
  if (url.isEmpty) {
    final source = target.querySelector('source');
    url = (source?.attributes['src'] ?? '').trim();
  }
  var poster = target.attributes['poster']?.trim();
  // YouTube embed 没有 poster 属性，用官方缩略图当预览图
  if ((poster == null || poster.isEmpty) && tag == 'iframe') {
    final m = RegExp(r'youtube(?:-nocookie)?\.com/embed/([A-Za-z0-9_-]{6,})')
        .firstMatch(url);
    if (m != null) poster = 'https://i.ytimg.com/vi/${m.group(1)}/hqdefault.jpg';
  }
  return _MediaInfo(tag, url, (poster == null || poster.isEmpty) ? null : poster);
}

String _attr(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

/// 规范化 iframe 播放地址：YouTube watch/v/shorts 链接转成 embed，
/// 并补上 playsinline（移动端内嵌播放不强制全屏）。
@visibleForTesting
String prepareEmbedUrl(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null) return raw;
  final host = uri.host.toLowerCase();
  String? videoId;
  if (host.endsWith('youtube.com') || host.endsWith('youtube-nocookie.com')) {
    if (uri.path == '/watch') {
      videoId = uri.queryParameters['v'];
    } else if (uri.path.startsWith('/shorts/') ||
        uri.path.startsWith('/embed/') ||
        uri.path.startsWith('/v/')) {
      final seg = uri.pathSegments.where((s) => s.isNotEmpty).toList();
      if (seg.length >= 2) videoId = seg[1];
    }
  } else if (host == 'youtu.be') {
    videoId = uri.pathSegments.where((s) => s.isNotEmpty).firstOrNull;
  }
  if (videoId != null && videoId.isNotEmpty) {
    final q = <String, String>{
      'playsinline': '1',
      'rel': '0',
      'autoplay': '1',
    };
    return Uri.https('www.youtube.com', '/embed/$videoId', q).toString();
  }
  if ((host.endsWith('youtube.com') || host.endsWith('youtube-nocookie.com')) &&
      uri.path.startsWith('/embed/')) {
    final q = Map<String, String>.from(uri.queryParameters);
    q.putIfAbsent('playsinline', () => '1');
    q.putIfAbsent('rel', () => '0');
    q.putIfAbsent('autoplay', () => '1');
    return uri.replace(queryParameters: q).toString();
  }
  // Bilibili 播放器：补 autoplay=1，点开内嵌媒体后直接起播，不用再点一次播放键
  if (host == 'player.bilibili.com' ||
      (host.endsWith('.bilibili.com') && uri.path.startsWith('/player.html'))) {
    final q = Map<String, String>.from(uri.queryParameters);
    q.putIfAbsent('autoplay', () => '1');
    return uri.replace(queryParameters: q).toString();
  }
  // Bilibili 视频页链接转成官方内嵌播放器
  final bili = host.endsWith('bilibili.com') ? host : '';
  if (bili.isNotEmpty &&
      uri.pathSegments.length >= 2 &&
      uri.pathSegments[0] == 'video') {
    final id = uri.pathSegments[1];
    if (id.startsWith('BV') || id.startsWith('bv')) {
      return Uri.https('player.bilibili.com', '/player.html', {
        'bvid': id,
        'autoplay': '1',
      }).toString();
    }
    if (id.startsWith('av') || id.startsWith('AV')) {
      return Uri.https('player.bilibili.com', '/player.html', {
        'aid': id.substring(2),
        'autoplay': '1',
      }).toString();
    }
  }
  return raw.trim();
}

/// 生成的播放器页面（给内嵌 WebView 用）
@visibleForTesting
String buildMediaDocument(String html) {
  final info = _parseMedia(html);
  if (info == null || info.url.isEmpty) return '<html><body></body></html>';
  final url = _attr(info.url);
  final String body;
  if (info.tag == 'iframe') {
    final embed = _attr(prepareEmbedUrl(info.url));
    body =
        '<iframe src="$embed" allow="autoplay; encrypted-media; picture-in-picture; fullscreen" allowfullscreen></iframe>';
  } else if (info.tag == 'audio') {
    body = '<audio controls autoplay preload="metadata" src="$url"></audio>';
  } else {
    final poster = info.poster == null ? '' : ' poster="${_attr(info.poster!)}"';
    body = '<video controls autoplay playsinline preload="metadata"$poster src="$url"></video>'
        '<button id="modu-fs" type="button" title="全屏" aria-label="全屏">'
        '<svg width="15" height="15" viewBox="0 0 16 16" fill="currentColor">'
        '<path d="M1 1h5v2H3.4l3.3 3.3-1.4 1.4L2 4.4V6H1V1zm14 14h-5v-2h2.6'
        'L9.3 9.7l1.4-1.4L14 11.6V10h1v5z"/></svg></button>';
  }
  return '''<!doctype html>
<html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>
html,body{margin:0;padding:0;width:100%;height:100%;background:#000;overflow:hidden}
video,iframe{width:100%;height:100%;border:0;display:block;background:#000}
audio{width:100%;height:54px;display:block;margin:0;background:#17181c}
video::-webkit-media-controls-fullscreen-button{display:none!important}
#modu-fs{position:absolute;top:6px;left:6px;width:32px;height:32px;padding:0;border:0;border-radius:9px;background:rgba(24,24,28,.9);color:#fff;display:none;align-items:center;justify-content:center;cursor:pointer;z-index:2147483647}
#modu-fs.show{display:flex}
</style></head><body>$body
<script>
(function(){
  var m = document.querySelector('video, audio');
  if (!m) return;
  var tryPlay = function(){ var p = m.play(); if (p && p.catch) p.catch(function(){}); };
  tryPlay();
  m.addEventListener('canplay', tryPlay, { once: true });
  document.addEventListener('click', tryPlay, { once: true });
  var fsb = document.getElementById('modu-fs');
  var bridge = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.msgToNative;
  if (fsb && bridge) {
    fsb.classList.add('show');
    fsb.addEventListener('click', function(e){
      e.preventDefault();
      e.stopPropagation();
      bridge.postMessage('modu-fullscreen');
    });
  }
})();
</script>
</body></html>''';
}
