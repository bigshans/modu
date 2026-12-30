import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:webkit_webview_wayland_view/webkit_webview_wayland_view.dart';
import 'package:webview_all/webview_all.dart' as wva;

/// 内嵌浏览器的平台无关壳。
///
/// - Android / iOS / macOS / Windows：`webview_all`（= 原来的 `webview_flutter` API；
///   Windows 上是 WebView2）。
/// - Linux：`webkit_webview` + `webkit_webview_wayland_view`。网页跑在独立的
///   host 进程里、由嵌套的 Wayland 合成器出一张纹理贴进 Flutter，Flutter 控件
///   可以盖在上面。之前 Linux 走 `webview_all_linux` 是把 GTK 子窗口叠在
///   Flutter 窗口上，在 KDE Wayland + NVIDIA 上会闪一下就消失，所以换了。
abstract class WebViewHost {
  Widget buildView(BuildContext context);

  /// 注册一段在每个新文档创建时执行的脚本（去广告用）。必须在 [load] 前调用。
  Future<void> addInitScript(String source);

  Future<void> load(Uri url);

  /// 直接加载一段 HTML（阅读页内联视频/音频播放器用）
  Future<void> loadHtmlString(String html, {String? baseUrl});

  Future<void> runJavaScript(String javaScript);

  /// 返回 JS 结果（已解 JSON）；解不出来就返回原始字符串。
  Future<Object?> runJavaScriptResult(String javaScript);

  Future<String?> title();

  Future<String?> currentUrl();

  Future<void> reload();

  /// 网页进入/退出全屏（HTML5 视频全屏、元素全屏）时的回调。
  ///
  /// [onEnter] 的参数非空时（Android 会把原生视频视图单独交出来），必须
  /// 显示这个视图；其余平台为 null，把 [buildView] 放大到全屏即可。
  void setFullscreenCallbacks({
    required void Function(Widget? content) onEnter,
    required void Function() onExit,
  });

  /// 请求网页退出全屏；平台不支持或页面已不在全屏时返回 false。
  Future<bool> exitFullscreen();

  /// Linux 下不经过 WebKit 原生全屏，直接用样式把页面里的视频/元素铺满视口。
  /// 用来避开 WebKitGTK 原生视频全屏在嵌套合成器里黑屏、以及反复进出异常的问题。
  Future<void> setForcedFullscreen(bool enabled);

  /// 接收页面里 `window.webkit.messageHandlers.msgToNative.postMessage` 的消息（Linux）。
  void setOnWebMessage(void Function(String message)? callback);

  Future<void> dispose();
}

/// 建一个当前平台的内嵌浏览器。
///
/// [onPageStarted] / [onPageFinished] / [onError] 是页面生命周期回调；
/// [allowNavigation] 返回 true 表示留在内嵌浏览器里，false 表示拦下来
/// （外部协议由调用方自己 `launchUrl`）。
Future<WebViewHost> createWebViewHost({
  required void Function(String url) onPageStarted,
  required void Function(String url) onPageFinished,
  required void Function(String message) onError,
  required bool Function(String url) allowNavigation,
  bool allowAutoplay = false,
}) async {
  if (Platform.isLinux) {
    return _WebkitHost.create(
      onPageStarted: onPageStarted,
      onPageFinished: onPageFinished,
      onError: onError,
      allowNavigation: allowNavigation,
      allowAutoplay: allowAutoplay,
    );
  }
  return _WebViewAllHost.create(
    onPageStarted: onPageStarted,
    onPageFinished: onPageFinished,
    onError: onError,
    allowNavigation: allowNavigation,
    allowAutoplay: allowAutoplay,
  );
}

// --------------------------------------------------------------- webview_all

class _WebViewAllHost implements WebViewHost {
  _WebViewAllHost._(this._controller);

  static Future<_WebViewAllHost> create({
    required void Function(String url) onPageStarted,
    required void Function(String url) onPageFinished,
    required void Function(String message) onError,
    required bool Function(String url) allowNavigation,
    bool allowAutoplay = false,
  }) async {
    final controller = wva.WebViewController();
    // 配置要等平台侧真正落下去再 load，否则回调/设置可能赶不上第一次导航
    await controller.setJavaScriptMode(wva.JavaScriptMode.unrestricted);
    await controller.setBackgroundColor(const Color(0x00000000));
    await controller.setNavigationDelegate(
      wva.NavigationDelegate(
        onPageStarted: onPageStarted,
        onPageFinished: onPageFinished,
        onWebResourceError: (error) {
          if (error.isForMainFrame ?? true) onError(error.description);
        },
        onNavigationRequest: (request) => allowNavigation(request.url)
            ? wva.NavigationDecision.navigate
            : wva.NavigationDecision.prevent,
      ),
    );
    if (allowAutoplay) {
      // 阅读页播放器：用户已经点过一次，页面里的媒体直接播，别再要一次手势
      try {
        await controller.setMediaPlaybackRequiresUserGesture(false);
      } catch (_) {}
    }
    return _WebViewAllHost._(controller);
  }

  final wva.WebViewController _controller;
  final Completer<void> _viewMounted = Completer<void>();

  /// Android 的 Surface 平台视图是异步创建的：先 load 完再挂上去，页面可能
  /// 停在白屏不重绘，得手动点刷新才出来。等 widget 挂上再给一点时间。
  Future<void> _waitForViewMounted() async {
    if (!Platform.isAndroid) return;
    if (!_viewMounted.isCompleted) {
      try {
        await _viewMounted.future.timeout(const Duration(seconds: 3));
      } catch (_) {}
    }
    await Future<void>.delayed(const Duration(milliseconds: 120));
  }

  @override
  Widget buildView(BuildContext context) => _WebViewMount(
        onMounted: () {
          if (!_viewMounted.isCompleted) _viewMounted.complete();
        },
        child: wva.WebViewWidget(controller: _controller),
      );

  @override
  Future<void> addInitScript(String source) async {
    await _controller.tryAddUserScript(
      wva.WebViewUserScript(
        source: source,
        injectionTime: wva.WebViewUserScriptInjectionTime.documentStart,
      ),
    );
  }

  @override
  Future<void> load(Uri url) async {
    await _waitForViewMounted();
    await _controller.loadRequest(url);
  }

  @override
  Future<void> loadHtmlString(String html, {String? baseUrl}) async {
    await _waitForViewMounted();
    await _controller.loadHtmlString(html, baseUrl: baseUrl);
  }

  @override
  Future<void> runJavaScript(String javaScript) => _controller.runJavaScript(javaScript);

  @override
  Future<Object?> runJavaScriptResult(String javaScript) =>
      _controller.runJavaScriptReturningResult(javaScript);

  @override
  Future<String?> title() => _controller.getTitle();

  @override
  Future<String?> currentUrl() => _controller.currentUrl();

  @override
  Future<void> reload() => _controller.reload();

  @override
  void setFullscreenCallbacks({
    required void Function(Widget? content) onEnter,
    required void Function() onExit,
  }) {
    // 不支持全屏事件的平台（旧系统等）会在这里抛错，忽略即可，页面照常能播
    unawaited(() async {
      try {
        await _controller.setFullscreenDelegate(
          wva.WebViewFullscreenDelegate(
            onEnter: (request) async => onEnter(request.content),
            onExit: onExit,
          ),
        );
      } catch (_) {}
    }());
  }

  @override
  Future<bool> exitFullscreen() async {
    try {
      return await _controller.exitFullscreen();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> setForcedFullscreen(bool enabled) async {}

  @override
  void setOnWebMessage(void Function(String message)? callback) {}

  @override
  Future<void> dispose() async {}
}

/// 在首帧之后回调 [onMounted]：此时 WebViewWidget 已进入树、平台视图创建请求已发出。
class _WebViewMount extends StatefulWidget {
  const _WebViewMount({required this.onMounted, required this.child});

  final VoidCallback onMounted;
  final Widget child;

  @override
  State<_WebViewMount> createState() => _WebViewMountState();
}

class _WebViewMountState extends State<_WebViewMount> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.onMounted());
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

// ------------------------------------------------------------- webkit_webview

class _WebkitHost implements WebViewHost {
  _WebkitHost._(this._controller);

  final WebkitWaylandController _controller;
  String? _tempHtmlPath;
  void Function(Widget? content)? _onFullscreenEnter;
  void Function()? _onFullscreenExit;
  bool _fullscreenListening = false;
  void Function(String message)? _onWebMessage;

  /// Linux 上 WebKitGTK 的原生视频全屏在嵌套合成器里会整屏黑屏。
  /// 监听到原生全屏后先通知上层铺开自己的全屏界面，再立刻退出 WebKit 的
  /// 原生全屏并把它原来的全屏元素固定铺满视口；这次退出事件不再上报。
  bool _suppressNativeExit = false;

  static Future<_WebkitHost> create({
    required void Function(String url) onPageStarted,
    required void Function(String url) onPageFinished,
    required void Function(String message) onError,
    required bool Function(String url) allowNavigation,
    bool allowAutoplay = false,
  }) async {
    final controller = await WebkitWaylandController.create(
      configuration: allowAutoplay
          ? const WebkitConfiguration(
              autoplayPolicy: WebkitAutoplayPolicy.allow,
            )
          : const WebkitConfiguration(),
    );

    // WebKit 这边没有直接给 pageStarted/pageFinished，只有“是否在导航中”的
    // ValueListenable，翻边沿代替。
    var navigating = false;
    controller.isNavigating.addListener(() {
      final now = controller.isNavigating.value;
      if (now == navigating) return;
      navigating = now;
      if (now) {
        onPageStarted('');
      } else {
        onPageFinished('');
      }
    });

    controller.setOnUrlRequestCallback(allowNavigation);
    controller.setOnWebProcessTerminatedCallback((reason) {
      onError('页面进程已退出（$reason）');
    });

    return _WebkitHost._(controller);
  }

  @override
  Widget buildView(BuildContext context) => _controller.buildView(context);

  @override
  Future<void> addInitScript(String source) async {
    _controller.addScriptToExecuteOnDocumentCreated(source);
  }

  @override
  Future<void> load(Uri url) async => _controller.launch(url.toString());

  @override
  Future<void> loadHtmlString(String html, {String? baseUrl}) async {
    final name =
        'modu_media_${DateTime.now().microsecondsSinceEpoch}_${identityHashCode(this)}.html';
    final file = File('${Directory.systemTemp.path}/$name');
    await file.writeAsString(html);
    _tempHtmlPath = file.path;
    _controller.launch(Uri.file(file.path).toString());
  }

  @override
  Future<void> runJavaScript(String javaScript) async {
    await _controller.evaluateJavaScript(javaScript);
  }

  @override
  Future<Object?> runJavaScriptResult(String javaScript) async {
    final raw = await _controller.evaluateJavaScript(javaScript);
    if (raw == null) return null;
    try {
      return jsonDecode(raw);
    } catch (_) {
      return raw;
    }
  }

  Future<Object?> _evalJson(String expression) async {
    final raw = await _controller.evaluateJavaScript(expression);
    if (raw == null) return null;
    try {
      return jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String?> title() async {
    final v = await _evalJson('document.title');
    return v is String ? v : null;
  }

  @override
  Future<String?> currentUrl() async {
    final v = await _evalJson('location.href');
    return v is String ? v : null;
  }

  @override
  Future<void> reload() => _controller.reload();

  @override
  void setFullscreenCallbacks({
    required void Function(Widget? content) onEnter,
    required void Function() onExit,
  }) {
    _onFullscreenEnter = onEnter;
    _onFullscreenExit = onExit;
    if (_fullscreenListening) return;
    _fullscreenListening = true;
    _controller.isFullscreen.addListener(_handleFullscreenChanged);
  }

  void _handleFullscreenChanged() {
    if (_controller.isFullscreen.value) {
      _onFullscreenEnter?.call(null);
      unawaited(_fakeOutNativeFullscreen());
    } else if (_suppressNativeExit) {
      _suppressNativeExit = false;
    } else {
      _onFullscreenExit?.call();
    }
  }

  Future<void> _fakeOutNativeFullscreen() async {
    _suppressNativeExit = true;
    try {
      final raw = await runJavaScriptResult(_linuxFakeFullscreenJs);
      if (raw != true && raw != 'true') _suppressNativeExit = false;
    } catch (_) {
      _suppressNativeExit = false;
    }
  }

  @override
  Future<bool> exitFullscreen() async {
    try {
      // exitFullscreen 返回 false：Linux 上原生全屏已经在进入时退掉，
      // 上层拿到 false 就立刻收起自己的全屏界面，不用等原生回调。
      await runJavaScriptResult(_linuxRestoreFullscreenJs);
      await runJavaScriptResult(_linuxExitNativeFullscreenJs);
      if (_controller.isFullscreen.value) _suppressNativeExit = true;
    } catch (_) {}
    return false;
  }

  @override
  Future<void> setForcedFullscreen(bool enabled) async {
    try {
      await runJavaScriptResult(
        enabled ? _linuxApplyForcedFullscreenJs : _linuxRestoreFullscreenJs,
      );
    } catch (_) {}
  }

  @override
  void setOnWebMessage(void Function(String message)? callback) {
    final old = _onWebMessage;
    if (old != null) _controller.removeOnWebMessageReceivedCallback(old);
    _onWebMessage = callback;
    if (callback != null) _controller.addOnWebMessageReceivedCallback(callback);
  }

  @override
  Future<void> dispose() async {
    if (_fullscreenListening) {
      _controller.isFullscreen.removeListener(_handleFullscreenChanged);
      _fullscreenListening = false;
    }
    final msg = _onWebMessage;
    _onWebMessage = null;
    if (msg != null) _controller.removeOnWebMessageReceivedCallback(msg);
    final path = _tempHtmlPath;
    _tempHtmlPath = null;
    if (path != null) {
      try {
        await File(path).delete();
      } catch (_) {}
    }
    await _controller.dispose();
  }
}


const String _linuxApplyForcedFullscreenJs = r"""
(function(){
  var d = document;
  var el = d.fullscreenElement || d.webkitFullscreenElement || d.querySelector('video, iframe');
  if (!el) return false;
  var st = window.__moduFullscreenRestore;
  if (st && st.el !== el) {
    var old = st.el;
    if (old) {
      if (st.style === null || st.style === undefined) old.removeAttribute('style');
      else old.setAttribute('style', st.style);
    }
    st = null;
  }
  if (!st) {
    window.__moduFullscreenRestore = { el: el, style: el.getAttribute('style') };
  }
  var s = el.style;
  s.setProperty('position', 'fixed', 'important');
  s.setProperty('inset', '0', 'important');
  s.setProperty('width', '100vw', 'important');
  s.setProperty('height', '100vh', 'important');
  s.setProperty('max-width', 'none', 'important');
  s.setProperty('max-height', 'none', 'important');
  s.setProperty('margin', '0', 'important');
  s.setProperty('padding', '0', 'important');
  s.setProperty('z-index', '2147483646', 'important');
  s.setProperty('background', '#000', 'important');
  s.setProperty('object-fit', 'contain', 'important');
  return true;
})()
""";

/// 退出 WebKit 原生全屏前，把原来的全屏元素固定铺满视口：
/// 退出原生全屏后页面还在，元素仍按全屏布局显示（避免只剩页面原位置的小画面）。
const String _linuxFakeFullscreenJs = r"""
(function(){
  var d = document;
  var el = d.fullscreenElement || d.webkitFullscreenElement;
  if (!el) return false;
  var st = window.__moduFullscreenRestore;
  if (st && st.el !== el) {
    var old = st.el;
    if (old) {
      if (st.style === null || st.style === undefined) old.removeAttribute('style');
      else old.setAttribute('style', st.style);
    }
    st = null;
  }
  if (!st) {
    window.__moduFullscreenRestore = { el: el, style: el.getAttribute('style') };
  }
  var s = el.style;
  s.setProperty('position', 'fixed', 'important');
  s.setProperty('inset', '0', 'important');
  s.setProperty('width', '100vw', 'important');
  s.setProperty('height', '100vh', 'important');
  s.setProperty('max-width', 'none', 'important');
  s.setProperty('max-height', 'none', 'important');
  s.setProperty('margin', '0', 'important');
  s.setProperty('padding', '0', 'important');
  s.setProperty('z-index', '2147483646', 'important');
  s.setProperty('background', '#000', 'important');
  s.setProperty('object-fit', 'contain', 'important');
  var exit = d.exitFullscreen || d.webkitExitFullscreen || d.webkitCancelFullScreen;
  if (typeof exit === 'function') {
    var p = exit.call(d);
    if (p && p.catch) p.catch(function(){});
  }
  return true;
})()
""";

const String _linuxRestoreFullscreenJs = r"""
(function(){
  var st = window.__moduFullscreenRestore;
  if (!st) return false;
  window.__moduFullscreenRestore = null;
  var el = st.el;
  if (el) {
    if (st.style === null || st.style === undefined) el.removeAttribute('style');
    else el.setAttribute('style', st.style);
  }
  return true;
})()
""";

const String _linuxExitNativeFullscreenJs = r"""
(function(){
  var d = document;
  var el = d.fullscreenElement || d.webkitFullscreenElement;
  if (!el) return false;
  var exit = d.exitFullscreen || d.webkitExitFullscreen || d.webkitCancelFullScreen;
  if (typeof exit !== 'function') return false;
  var p = exit.call(d);
  if (p && p.catch) p.catch(function(){});
  return true;
})()
""";
