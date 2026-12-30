import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/readability.dart';
import '../services/fullscreen_mode.dart';
import '../services/media_guard.dart';
import '../services/translation.dart';
import '../state/providers.dart';
import '../theme.dart';
import 'notice.dart';
import 'translation_view_bar.dart';
import 'webview_host.dart';
import 'webview_js.dart';
import 'motion.dart';

/// 内嵌 WebView 是否可用。
///
/// Android / iOS / macOS / Windows 走 `webview_all`（Windows 上是 WebView2），
/// Linux 走 `webkit_webview` 的纹理合成（见 [WebViewHost]）。
bool get embeddedWebViewSupported =>
    Platform.isAndroid ||
    Platform.isIOS ||
    Platform.isMacOS ||
    Platform.isLinux ||
    Platform.isWindows;

/// 用内嵌 WebView 打开网页：站点的人机验证（PoW/JS 挑战）和 JS 渲染交给真浏览器环境，
/// 打开后停在原始网页，需要时再点顶栏的阅读模式按钮提取正文、按阅读版式展示。
/// 整页翻译按沉浸式的做法：按块级容器分组、译文插在容器内部、双语 / 仅译文随时切。
Future<void> openWebPage(
  BuildContext context, {
  required String url,
  String title = '',
}) async {
  // 离开文章去内嵌阅读前，先把正在播放的内联视频/音频暂停，
  // 否则播放器还挂在后台，声音会继续响。
  unawaited(MediaGuard.pauseAll());
  try {
    await Navigator.of(context, rootNavigator: true).push(
      moduPageRoute(
        builder: (_) => WebPage(initialUrl: url, title: title),
      ),
    );
  } finally {
    // 回到原页面时恢复被卸掉 src 的嵌入 iframe（不会自动播放）
    unawaited(MediaGuard.resumeAll());
  }
}

/// 网页里的一个待翻译块（一个块级容器里的文字合成一条）
@immutable
class WebTextUnit {
  const WebTextUnit({required this.id, required this.text});

  final int id;
  final String text;

  @override
  bool operator ==(Object other) =>
      other is WebTextUnit && other.id == id && other.text == text;

  @override
  int get hashCode => Object.hash(id, text);

  @override
  String toString() => 'WebTextUnit($id, ${text.length}字)';
}

/// 解析 `window.__modu.collect()` 的返回值。
///
/// Android 的 `evaluateJavascript` 永远返回**JSON 编码后的字符串**
/// （页面里返回数组时拿到的是 `[[0,"文字",1]]` 这段文本），
/// 而 iOS/macOS 的 WKWebView 直接给原生 List，两端形态不一样，
/// 所以对字符串反复解到非字符串为止。以前只解一层再强转 `List`，
/// 在 Android 上必然抛类型错误——手机上「翻译此页」就是这么挂的。
@visibleForTesting
List<WebTextUnit> parseWebTextUnits(Object? raw) {
  Object? value = raw;
  for (var i = 0; i < 3 && value is String; i++) {
    final text = value;
    if (text.trim().isEmpty) return const [];
    try {
      value = jsonDecode(text);
    } catch (_) {
      return const [];
    }
  }
  if (value is! List) return const [];

  final out = <WebTextUnit>[];
  for (final item in value) {
    if (item is List && item.length >= 2) {
      final id = item[0];
      final text = item[1];
      if (id is! num || text is! String || text.trim().isEmpty) continue;
      out.add(WebTextUnit(id: id.toInt(), text: text));
    } else if (item is Map) {
      final id = item['id'] ?? item['i'];
      final text = item['text'];
      if (id is! num || text is! String || text.trim().isEmpty) continue;
      out.add(WebTextUnit(id: id.toInt(), text: text));
    }
  }
  return out;
}

/// 解析 `evaluateJavascript` 返回的字符串结果。
///
/// Android 会把结果再套一层 JSON 编码（`"\"<html>...\""`），
/// iOS/macOS/Linux 可能直接给字符串；这里统一解开到真正的文本。
@visibleForTesting
String? parseWebString(Object? raw) {
  Object? value = raw;
  for (var i = 0; i < 4; i++) {
    if (value is! String) return null;
    final text = value;
    final trimmed = text.trimLeft();
    if (trimmed.isEmpty || trimmed == 'null' || trimmed == 'undefined') {
      return null;
    }
    if (!trimmed.startsWith('"')) return text;
    try {
      final decoded = jsonDecode(text);
      if (decoded is String) {
        value = decoded;
        continue;
      }
    } catch (_) {
      return text;
    }
    return text;
  }
  return value is String ? value : null;
}

/// 解析 `window.__modu.collectWindow()` 的返回值：`{units: [[id,text],...], tick: n}`
@visibleForTesting
({List<WebTextUnit> units, int tick}) parseWebWindowResult(Object? raw) {
  Object? value = raw;
  for (var i = 0; i < 3 && value is String; i++) {
    final text = value;
    if (text.trim().isEmpty) return (units: const [], tick: -1);
    try {
      value = jsonDecode(text);
    } catch (_) {
      return (units: const [], tick: -1);
    }
  }
  if (value is List) {
    return (units: parseWebTextUnits(value), tick: -1);
  }
  if (value is! Map) return (units: const [], tick: -1);
  final units = parseWebTextUnits(value['units']);
  final tickRaw = value['tick'];
  final tick = tickRaw is num
      ? tickRaw.toInt()
      : (tickRaw is String ? int.tryParse(tickRaw) ?? -1 : -1);
  return (units: units, tick: tick);
}

class WebPage extends ConsumerStatefulWidget {
  const WebPage({
    super.key,
    required this.initialUrl,
    this.title = '',
  });
  final String initialUrl;
  final String title;

  @override
  ConsumerState<WebPage> createState() => _WebPageState();
}

class _WebPageState extends ConsumerState<WebPage> {
  WebViewHost? _host;
  int? _guardId;
  bool _loading = true;

  /// 当前这一次翻译在跑
  bool _translating = false;

  /// 正在提取正文 / 切换阅读模式
  bool _readerBusy = false;

  /// 当前页面处于阅读模式（网页里盖了一层 #modu-reader）
  bool _reader = false;

  /// 网页内部进入全屏（视频或元素全屏）：隐藏顶栏/翻译条，让 WebView 铺满窗口
  bool _fullscreen = false;

  /// Android 全屏视频的原生视图（WebView 自己不再画它，必须由应用显示）
  Widget? _fullscreenContent;

  /// 页面上已经有译文
  bool _hasTranslation = false;
  WebTrView _view = WebTrView.bilingual;

  /// 隐藏前的显示方式，取消隐藏时回到它
  WebTrView _lastView = WebTrView.bilingual;

  String? _pageTitle;
  String? _message;

  /// 每次「开始翻译 / 页面跳走 / 手动停止」都 +1，
  /// 迟到的异步结果凭它对不上号就不再回注，避免翻着翻着跳到新页面被写脏
  int _runId = 0;

  /// 每次主文档导航 +1，专门给「页面就绪探测」用。
  /// 不用 [_runId]：翻译也会改它，会误把探测停掉。
  int _navSeq = 0;

  /// 已经做过「注入脚本 + 取标题」的导航序号，避免重复注入
  int _preparedNav = -1;

  /// 已经开启就绪轮询的导航序号
  int _watchedNav = -1;

  int _done = 0;
  int _total = 0;

  /// 每次只看当前视口上下这一段窗口，翻完再随滚动继续
  static const _windowUnits = 12;
  static const _translateBatch = 8;

  /// 每次回注多少条，别把平台通道的消息撑大（小一点展示更实时）
  static const _injectBatch = 4;

  /// 视口懒翻译队列：待翻 / 失败都按页面元素 id 记着，停止后还能继续或重试
  final Map<int, WebTextUnit> _pendingUnits = {};
  final List<int> _pendingOrder = [];
  final Map<int, WebTextUnit> _failedUnits = {};
  final Map<int, int> _failedAttempts = {};
  final Map<int, String> _failedErrors = {};
  int _lastScrollTick = -1;
  int _trGen = 0;
  DateTime _nextRetryAt = DateTime.fromMillisecondsSinceEpoch(0);

  void _resetTranslationData() {
    _trGen++;
    _pendingOrder.clear();
    _pendingUnits.clear();
    _failedUnits.clear();
    _failedAttempts.clear();
    _failedErrors.clear();
    _lastScrollTick = -1;
    _nextRetryAt = DateTime.fromMillisecondsSinceEpoch(0);
  }

  @override
  void initState() {
    super.initState();
    _guardId = MediaGuard.register(
      pause: _pausePlayback,
      resume: _resumePausedMedia,
    );
    final bilingual = ref.read(settingsProvider).bilingual;
    _lastView = bilingual ? WebTrView.bilingual : WebTrView.translated;
    _view = _lastView;
    unawaited(_initHost());
  }

  Future<void> _initHost() async {
    final adBlock = ref.read(settingsProvider).adBlock;
    late final WebViewHost host;
    final creating = createWebViewHost(
      onPageStarted: (_) {
        if (!mounted) return;
        _runId++;
        _resetTranslationData();
        final nav = ++_navSeq;
        setState(() {
          _loading = true;
          _reader = false;
          _readerBusy = false;
          _translating = false;
          _hasTranslation = false;
          _done = 0;
          _total = 0;
          _message = null;
        });
        _ensureWatch(host, nav);
      },
      onPageFinished: (_) async {
        if (!mounted) return;
        await _finishPageLoad(host, _navSeq);
      },
      onError: (description) {
        if (!mounted) return;
        _navSeq++;
        setState(() {
          _loading = false;
          _message = '加载失败：$description';
        });
      },
      allowNavigation: (url) {
        // 站内跳转留在 WebView，外部协议（mailto、应用跳转）交给系统
        final uri = Uri.tryParse(url);
        final scheme = uri?.scheme;
        if (scheme == 'http' ||
            scheme == 'https' ||
            scheme == 'about' ||
            scheme == 'file') {
          return true;
        }
        if (uri != null) launchUrl(uri, mode: LaunchMode.externalApplication);
        return false;
      },
    );
    try {
      // 宿主进程起不来时不要把页面永远卡在「加载中」
      host = await creating.timeout(const Duration(seconds: 15));
    } catch (e) {
      unawaited(creating.then((h) => h.dispose(), onError: (_) {}));
      if (!mounted) return;
      setState(() {
        _loading = false;
        _message = '内嵌阅读启动失败：$e';
      });
      return;
    }
    if (!mounted) {
      await host.dispose();
      return;
    }
    if (adBlock) {
      try {
        await host.addInitScript(buildAdBlockJs());
      } catch (_) {}
    }
    host.setFullscreenCallbacks(
      onEnter: (content) => _setFullscreen(true, content: content),
      onExit: () => _setFullscreen(false),
    );
    setState(() => _host = host);
    try {
      await host.load(Uri.parse(widget.initialUrl));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _message = '页面加载失败：$e';
      });
      return;
    }
    // 某些平台/情况下 onPageStarted 可能没发，自己保底看一眼
    _ensureWatch(host, _navSeq);
  }

  void _ensureWatch(WebViewHost host, int nav) {
    if (_watchedNav == nav) return;
    _watchedNav = nav;
    unawaited(_watchPageReady(host, nav));
  }

  /// 页面就绪兜底：有些页面挂着永远不结束的广告/统计资源，
  /// WebKit/WebView 的 onPageFinished 就永远等不到，进度条会一直转。
  /// 这里轮询 `document.readyState`，到 interactive 就认为能看了。
  Future<void> _watchPageReady(WebViewHost host, int nav) async {
    for (var i = 0; i < 30; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      if (!mounted || nav != _navSeq || !_loading) return;
      String? state;
      try {
        final raw = await host
            .runJavaScriptResult('document.readyState')
            .timeout(const Duration(seconds: 2));
        state = parseWebString(raw) ?? (raw is String ? raw : null);
      } catch (_) {
        continue;
      }
      if (state == 'interactive' || state == 'complete') {
        await _finishPageLoad(host, nav);
        return;
      }
    }
    if (mounted && nav == _navSeq && _loading) {
      setState(() {
        _loading = false;
        _message = '页面加载较慢，可以先看看已显示的内容；不行就点刷新重试';
      });
    }
  }

  /// 结束加载态、取标题、注入脚本（每次导航只做一次）。
  /// 标题和脚本都加超时：单个 JS 求值卡住不能把整个页面拖在「加载中」。
  Future<void> _finishPageLoad(WebViewHost host, int nav) async {
    if (!mounted || nav != _navSeq) return;
    final first = _preparedNav != nav;
    if (first) {
      _preparedNav = nav;
      if (_loading) setState(() => _loading = false);
    }

    String? title;
    try {
      title = await host.title().timeout(const Duration(seconds: 3));
    } catch (_) {}
    if (!mounted || nav != _navSeq) return;
    if (title != null && title.trim().isNotEmpty && title != _pageTitle) {
      setState(() => _pageTitle = title);
    }
    if (!first) return;

    try {
      // 先把样式和 window.__modu 装好，用户点翻译时就不用等
      await host
          .runJavaScript(
            buildInstallJs(style: ref.read(settingsProvider).translationStyle),
          )
          .timeout(const Duration(seconds: 4));
      // documentStart 脚本没跑成功（某些平台不支持）时这里再兜一次
      if (mounted && nav == _navSeq && ref.read(settingsProvider).adBlock) {
        await host
            .runJavaScript(buildAdBlockJs())
            .timeout(const Duration(seconds: 4));
      }
    } catch (_) {}
  }

  void _setFullscreen(bool value, {Widget? content}) {
    if (!mounted || _fullscreen == value) return;
    // iOS/macOS 的 WKWebView 全屏由系统接管，应用侧不用动布局/窗口
    if (Platform.isIOS || Platform.isMacOS) return;
    setState(() {
      _fullscreen = value;
      _fullscreenContent = value ? content : null;
    });
    if (value) {
      enterAppFullscreenInBackground();
    } else {
      if (Platform.isLinux) {
        final host = _host;
        if (host != null) unawaited(host.exitFullscreen());
      }
      exitAppFullscreenInBackground();
    }
  }

  Future<void> _requestExitFullscreen() async {
    final host = _host;
    if (host != null) {
      var exited = false;
      try {
        exited = await host.exitFullscreen();
      } catch (_) {}
      if (exited) {
        Future<void>.delayed(const Duration(milliseconds: 700), () {
          if (mounted && _fullscreen) _setFullscreen(false);
        });
        return;
      }
    }
    _setFullscreen(false);
  }

  @override
  void dispose() {
    MediaGuard.unregister(_guardId);
    _guardId = null;
    if (_fullscreen) {
      _fullscreen = false;
      _fullscreenContent = null;
      exitAppFullscreenInBackground();
    }
    _navSeq++;
    _runId++;
    _resetTranslationData();
    final host = _host;
    _host = null;
    if (host != null) unawaited(_shutdownHost(host));
    super.dispose();
  }

  Future<void> _shutdownHost(WebViewHost host) async {
    try {
      await host
          .runJavaScript(buildPauseMediaJs())
          .timeout(const Duration(milliseconds: 400));
    } catch (_) {}
    try {
      await host.dispose();
    } catch (_) {}
  }

  Future<void> _pausePlayback() async {
    final host = _host;
    if (host == null) return;
    try {
      await host
          .runJavaScript(buildPauseMediaJs())
          .timeout(const Duration(milliseconds: 600));
    } catch (_) {}
  }

  Future<void> _resumePausedMedia() async {
    final host = _host;
    if (host == null) return;
    try {
      await host
          .runJavaScript(buildResumePausedMediaJs())
          .timeout(const Duration(milliseconds: 600));
    } catch (_) {}
  }

  // ------------------------------------------------------------ 翻译

  Future<void> _startTranslation({bool resetData = false}) async {
    final host = _host;
    if (host == null || _translating) return;
    final run = ++_runId;
    bool alive() => mounted && run == _runId && _host == host;
    if (resetData) _resetTranslationData();

    setState(() {
      _translating = true;
      if (resetData) {
        _done = 0;
        _total = 0;
        _hasTranslation = false;
      }
      _message = '正在翻译可见内容…';
    });

    try {
      await host.runJavaScript(
        buildInstallJs(style: ref.read(settingsProvider).translationStyle),
      );
      if (!alive()) return;
      // 重置 DOM 后把上次的显示方式补回去（仅译文/双语）
      if (_view != _lastView) {
        _view = _lastView;
        await host.runJavaScript(buildSetViewJs(_view.name));
      }
    } catch (e) {
      if (mounted && run == _runId) {
        setState(() {
          _translating = false;
          _message = '翻译失败：$e';
        });
      }
      return;
    }
    unawaited(_translationLoop(run, host));
  }

  /// 实时懒翻译主循环：先翻当前视口窗口，翻完等滚动，再抓下一窗口。
  Future<void> _translationLoop(int run, WebViewHost host) async {
    bool alive() => mounted && run == _runId && _host == host;
    try {
      while (alive()) {
        if (_view == WebTrView.hidden) {
          await Future<void>.delayed(const Duration(milliseconds: 400));
          continue;
        }
        if (_pendingOrder.isNotEmpty) {
          final batch = _takePendingBatch();
          if (batch.isNotEmpty) {
            await _translateUnits(batch, run, host);
            if (!alive()) return;
            continue;
          }
        }
        if (_failedUnits.isNotEmpty && _retryDue()) {
          _requeueFailed();
          continue;
        }
        if (_loading && _done == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          continue;
        }

        ({List<WebTextUnit> units, int tick}) res = (
          units: const <WebTextUnit>[],
          tick: _lastScrollTick,
        );
        try {
          final raw = await host.runJavaScriptResult(
            buildCollectWindowJs(_windowUnits, margin: 0.8),
          );
          res = parseWebWindowResult(raw);
        } catch (e) {
          if (alive()) setState(() => _message = '读取页面文字失败：$e');
          await Future<void>.delayed(const Duration(milliseconds: 700));
          continue;
        }
        if (!alive()) return;
        _lastScrollTick = res.tick;

        if (res.units.isNotEmpty) {
          _enqueueUnits(res.units);
          continue;
        }

        if (mounted) {
          setState(() {
            _message = _statusMessage();
            _total = _done;
          });
        }

        // 当前窗口翻完了：等用户滚动（或失败退避时间到了）再继续
        var wasHidden = _view == WebTrView.hidden;
        while (alive()) {
          await Future<void>.delayed(const Duration(milliseconds: 350));
          if (!alive()) return;
          if (_pendingOrder.isNotEmpty) break;
          if (_failedUnits.isNotEmpty && _retryDue()) break;
          if (_view == WebTrView.hidden) {
            wasHidden = true;
            continue;
          }
          if (wasHidden) break;
          final tick = await _currentScrollTick(host);
          if (!alive()) return;
          if (tick != _lastScrollTick) break;
        }
      }
    } catch (e) {
      if (alive()) {
        setState(() => _message = '翻译失败：$e');
      }
    } finally {
      if (alive() && mounted) {
        setState(() {
          _translating = false;
          _total = _done;
          _message = _statusMessage();
        });
      }
    }
  }

  Future<int> _currentScrollTick(WebViewHost host) async {
    try {
      final raw = await host.runJavaScriptResult(buildScrollTickJs());
      Object? value = raw;
      for (var i = 0; i < 3 && value is String; i++) {
        try {
          value = jsonDecode(value);
        } catch (_) {
          return -1;
        }
      }
      if (value is num) return value.toInt();
      if (value is String) return int.tryParse(value) ?? -1;
    } catch (_) {}
    return -1;
  }

  void _enqueueUnits(Iterable<WebTextUnit> units) {
    for (final u in units) {
      if (_pendingUnits.containsKey(u.id) || _failedUnits.containsKey(u.id)) {
        continue;
      }
      _pendingUnits[u.id] = u;
      _pendingOrder.add(u.id);
    }
  }

  List<WebTextUnit> _takePendingBatch() {
    final ids = _pendingOrder.take(_translateBatch).toList();
    if (ids.isEmpty) return const [];
    _pendingOrder.removeRange(0, ids.length);
    final out = <WebTextUnit>[];
    for (final id in ids) {
      final u = _pendingUnits.remove(id);
      if (u != null) out.add(u);
    }
    return out;
  }

  bool _retryDue() {
    if (_failedUnits.isEmpty) return false;
    if (DateTime.now().isBefore(_nextRetryAt)) return false;
    for (final id in _failedUnits.keys) {
      if ((_failedAttempts[id] ?? 0) < 3) return true;
    }
    return false;
  }

  void _requeueFailed() {
    for (final id in _failedUnits.keys.toList()) {
      if ((_failedAttempts[id] ?? 0) >= 3) continue;
      final u = _failedUnits.remove(id);
      if (u == null) continue;
      _pendingUnits[id] = u;
      _pendingOrder.add(id);
    }
    _nextRetryAt = DateTime.now().add(const Duration(seconds: 2));
  }

  void _noteFailure(WebTextUnit u, Object error) {
    final attempts = (_failedAttempts[u.id] ?? 0) + 1;
    _failedAttempts[u.id] = attempts;
    _failedUnits[u.id] = u;
    final message = error is TranslationException ? error.message : '$error';
    _failedErrors[u.id] = message;
    var delayMs = attempts <= 1 ? 1200 : (attempts == 2 ? 3000 : 8000);
    if (error is RateLimitedException) delayMs *= 2;
    final next = DateTime.now().add(Duration(milliseconds: delayMs));
    if (_nextRetryAt.isBefore(next)) _nextRetryAt = next;
  }

  String _statusMessage() {
    if (_failedUnits.isNotEmpty) {
      final err = _failedErrors.values.isEmpty ? '' : _failedErrors.values.last;
      final suffix = err.isEmpty ? '' : '：$err';
      return '已翻译 $_done 段，${_failedUnits.length} 段失败$suffix（更多 → 重试失败段落）';
    }
    if (_done == 0) return '这个页面没抓到可翻译的文字';
    return '已翻译 $_done 段 · 继续滚动会自动翻译';
  }

  Future<void> _translateUnits(
    List<WebTextUnit> batch,
    int run,
    WebViewHost host,
  ) async {
    bool alive() => mounted && run == _runId && _host == host;
    final gen = _trGen;
    final target = ref.read(settingsProvider).targetLang;
    final service = ref.read(translationServiceProvider);

    final units = <WebTextUnit>[];
    for (final u in batch) {
      if (u.text.trim().isEmpty) continue;
      if (TranslationService.isTargetLanguage(u.text, target)) continue;
      units.add(u);
    }
    if (units.isEmpty) return;

    final pending = <int, String>{};
    final failed = <int, Object>{};
    final injected = <int>{};
    Future<void>? flushFuture;

    Future<void> doFlush() async {
      try {
        while (pending.isNotEmpty) {
          if (!alive()) return;
          final batchMap = <int, String>{};
          for (final id in pending.keys.take(_injectBatch).toList()) {
            final text = pending.remove(id);
            if (text != null) batchMap[id] = text;
          }
          if (batchMap.isEmpty) continue;
          await host.runJavaScript(buildInjectJs(batchMap));
          if (!alive()) return;
          injected.addAll(batchMap.keys);
          if (mounted) {
            setState(() {
              _hasTranslation = true;
              _done += batchMap.length;
              if (_total < _done) _total = _done;
            });
          }
        }
      } catch (e) {
        for (final id in pending.keys.toList()) {
          failed[id] = e;
        }
        pending.clear();
      }
    }

    Future<void> flush() {
      final running = flushFuture;
      if (running != null) return running;
      final f = doFlush().whenComplete(() => flushFuture = null);
      flushFuture = f;
      return f;
    }

    if (mounted && alive()) {
      setState(() {
        _total = _done + units.length;
        _message = '翻译中 $_done/$_total';
      });
    }

    Map<int, String> result = const {};
    try {
      result = await service.translateSegments(
        [for (final u in units) u.text],
        target: target,
        onSegment: (i, text) {
          if (!alive()) return;
          pending[units[i].id] = text;
          if (pending.length >= _injectBatch) unawaited(flush());
        },
        onFailed: (i, error) {
          if (!alive()) return;
          failed[units[i].id] = error;
        },
        isCancelled: () => !alive(),
      );
    } catch (e) {
      for (final u in units) {
        if (!injected.contains(u.id)) failed[u.id] = e;
      }
    }
    if (alive()) await flush();

    if (!alive()) {
      // 被停止/取消：没翻完的放回队列，下次继续（页面已换/已重置就别放回旧元素）
      if (mounted && _host == host && _trGen == gen) {
        for (final u in units.reversed) {
          if (injected.contains(u.id)) continue;
          if (_pendingUnits.containsKey(u.id)) continue;
          _pendingUnits[u.id] = u;
          _pendingOrder.insert(0, u.id);
        }
      }
      return;
    }

    final lastError = failed.isEmpty ? null : failed.values.last;
    for (var i = 0; i < units.length; i++) {
      final u = units[i];
      if (injected.contains(u.id)) {
        _failedUnits.remove(u.id);
        _failedAttempts.remove(u.id);
        _failedErrors.remove(u.id);
        continue;
      }
      if (failed.containsKey(u.id)) {
        _noteFailure(u, failed[u.id]!);
      } else if (!result.containsKey(i)) {
        _noteFailure(u, lastError ?? TranslationException('翻译结果为空'));
      } else {
        _noteFailure(u, TranslationException('译文回填失败'));
      }
    }
    if (mounted && alive()) {
      setState(() {
        _total = _done;
        _message = _statusMessage();
      });
    }
  }

  void _stop() {
    if (!_translating) return;
    _runId++;
    setState(() {
      _translating = false;
      _total = _done;
      _message = _done == 0
          ? (_failedUnits.isEmpty ? '已停止' : '已停止，${_failedUnits.length} 段失败待重试')
          : '已停止，$_done 段已经翻好';
    });
  }

  Future<void> _setView(WebTrView view) async {
    if (view != WebTrView.hidden) _lastView = view;
    setState(() => _view = view);
    try {
      await _host!.runJavaScript(buildSetViewJs(view.name));
    } catch (_) {}
  }

  Future<void> _onTranslatePressed() async {
    if (_translating) {
      _stop();
      return;
    }
    if (_hasTranslation) {
      await _setView(_view == WebTrView.hidden ? _lastView : WebTrView.hidden);
      return;
    }
    await _startTranslation();
  }

  Future<void> _retryFailed() async {
    if (_failedUnits.isEmpty) return;
    for (final id in _failedUnits.keys) {
      _failedAttempts[id] = 0;
    }
    _failedErrors.clear();
    _nextRetryAt = DateTime.now().subtract(const Duration(seconds: 1));
    if (_view == WebTrView.hidden) await _setView(_lastView);
    if (_translating) {
      _requeueFailed();
      setState(() => _message = '正在重试失败段落…');
    } else {
      await _startTranslation();
    }
  }

  Future<void> _resumeTranslation() async {
    if (_translating || _host == null) return;
    if (_view == WebTrView.hidden) await _setView(_lastView);
    await _startTranslation();
  }

  /// 把页面恢复成被抓取前的样子（译文全拆、原文包装拆开）
  Future<void> _restoreOriginal() async {
    _runId++;
    _resetTranslationData();
    setState(() {
      _translating = false;
      _hasTranslation = false;
      _done = 0;
      _total = 0;
      _view = WebTrView.bilingual;
      _message = '已恢复原文';
    });
    try {
      await _host!.runJavaScript(buildResetJs());
    } catch (_) {}
  }

  Future<void> _retranslate() async {
    _runId++;
    _resetTranslationData();
    setState(() {
      _translating = false;
      _hasTranslation = false;
      _done = 0;
      _total = 0;
      _message = '正在重新翻译…';
    });
    try {
      await _host!.runJavaScript(buildResetJs());
    } catch (_) {}
    if (!mounted) return;
    await _startTranslation(resetData: true);
  }

  // ------------------------------------------------------------ 阅读模式

  Future<void> _toggleReader() async {
    if (_readerBusy) return;
    if (_reader) {
      await _exitReader();
    } else {
      await _enterReader();
    }
  }

  Future<void> _enterReader() async {
    final host = _host;
    if (host == null || _readerBusy) return;
    final nav = _navSeq;
    // 切换阅读模式会重建正文 DOM，旧译文会失效；如果用户已经翻过/正在翻，
    // 或开了自动翻译，进阅读模式后接着翻新正文，不用再手动点一次
    final keepTranslation =
        _hasTranslation ||
        _translating ||
        ref.read(settingsProvider).autoTranslate;
    setState(() {
      _readerBusy = true;
      _message = '正在提取正文…';
    });
    try {
      final url = await host.currentUrl() ?? widget.initialUrl;
      final raw = await host.runJavaScriptResult(buildReaderSnapshotJs());
      final html = parseWebString(raw);
      if (!mounted || nav != _navSeq) return;
      if (html == null || html.trim().isEmpty) {
        setState(() {
          _readerBusy = false;
          _message = '没抓到页面内容';
        });
        return;
      }

      String? title;
      try {
        title = await host.title();
      } catch (_) {}
      if (title == null || title.trim().isEmpty) title = _pageTitle;
      if (title == null || title.trim().isEmpty) title = widget.title;

      // 提取放到后台 isolate：大页面解析/去噪在 UI 线程上会直接卡死滚动和转圈
      final article = await extractReadableAsync(html, url: url);
      if (!mounted || nav != _navSeq) return;
      if (article.blocks.isEmpty) {
        setState(() {
          _readerBusy = false;
          _message = '这个页面没提取到正文';
        });
        return;
      }

      final shownTitle = article.title.trim().isNotEmpty
          ? article.title.trim()
          : title.trim();
      final articleHtml = buildReaderArticleHtml(
        title: shownTitle,
        byline: article.byline,
        blocks: article.blocks,
      );

      // 先清掉原页面上残留的译文包装，再盖上阅读层
      _runId++;
      _resetTranslationData();
      await host.runJavaScript(buildResetJs());
      await host.runJavaScript(
        buildReaderOnJs(
          articleHtml,
          fontSize: 18 * ref.read(readerFontScaleProvider),
          fontFamily: _readerFontFamily(),
          width: ref.read(readerWidthProvider).width,
          widthAuto: ref.read(readerWidthProvider).auto,
        ),
      );
      if (!mounted || nav != _navSeq) return;
      setState(() {
        _reader = true;
        _readerBusy = false;
        _translating = false;
        _hasTranslation = false;
        _done = 0;
        _total = 0;
        _view = _lastView;
        _message = null;
      });
      if (keepTranslation) {
        // 等阅读层先画一帧再开始翻译，切过去立刻可见，不会一起卡
        unawaited(
          Future<void>.delayed(const Duration(milliseconds: 80), () async {
            if (mounted && _reader) await _startTranslation(resetData: true);
          }),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _readerBusy = false;
        _message = '阅读模式失败：$e';
      });
    }
  }

  Future<void> _exitReader() async {
    final host = _host;
    if (host == null) return;
    final keepTranslation =
        _hasTranslation ||
        _translating ||
        ref.read(settingsProvider).autoTranslate;
    setState(() => _readerBusy = true);
    _runId++;
    _resetTranslationData();
    try {
      await host.runJavaScript(buildReaderOffJs());
      await host.runJavaScript(buildResetJs());
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _reader = false;
      _readerBusy = false;
      _translating = false;
      _hasTranslation = false;
      _done = 0;
      _total = 0;
      _view = _lastView;
      _message = null;
    });
    if (keepTranslation) await _startTranslation(resetData: true);
  }

  /// 阅读层用的 CSS 字体栈：跟「正文字体」设置保持一致
  String _readerFontFamily() {
    final f = ref.read(readingFontProvider);
    final choice = ref.read(readerFontProvider);
    final names = <String>[
      if (f.family != null && f.family!.isNotEmpty) f.family!,
      ...f.fallback,
    ];
    final stack = names.map((n) => '"$n"').join(',');
    // 内嵌阅读跑在网页里，拿不到 Flutter 打包的 ModuSerif，
    // 所以末尾补上系统里实际存在的字体：衬线用宋体类兜底，无衬线用微软雅黑。
    const serifTail =
        '-apple-system,BlinkMacSystemFont,"Segoe UI","PingFang SC","Noto Serif SC","Songti SC","SimSun",serif';
    const sansTail =
        '-apple-system,BlinkMacSystemFont,"Segoe UI","PingFang SC","Microsoft YaHei","Noto Sans SC",sans-serif';
    final tail = (choice == ReaderFont.serif ||
            choice == ReaderFont.kai ||
            choice == ReaderFont.custom)
        ? serifTail
        : sansTail;
    return stack.isEmpty ? tail : '$stack,$tail';
  }

  void _refreshReaderStyle() {
    final host = _host;
    if (host == null || !_reader) return;
    unawaited(() async {
      try {
        await host.runJavaScript(
          buildReaderStyleJs(
            fontSize: 18 * ref.read(readerFontScaleProvider),
            fontFamily: _readerFontFamily(),
            width: ref.read(readerWidthProvider).width,
            widthAuto: ref.read(readerWidthProvider).auto,
          ),
        );
      } catch (_) {}
    }());
  }

  Future<void> _copyLink() async {
    final url = await _host?.currentUrl() ?? widget.initialUrl;
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    showNotice(context, '链接已复制', duration: const Duration(seconds: 2));
  }

  Future<void> _openExternal() async {
    final url = await _host?.currentUrl() ?? widget.initialUrl;
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  Future<void> _onMenu(String action) async {
    switch (action) {
      case 'retry_failed':
        await _retryFailed();
      case 'resume':
        await _resumeTranslation();
      case 'retranslate':
        await _retranslate();
      case 'restore':
        await _restoreOriginal();
      case 'refresh':
        _host?.reload();
      case 'copy':
        await _copyLink();
      case 'external':
        await _openExternal();
    }
  }

  // ------------------------------------------------------------ UI

  PopupMenuEntry<String> _menuItem(String value, String label) {
    return PopupMenuItem<String>(
      value: value,
      height: 42,
      child: Text(label, style: const TextStyle(fontSize: 13.5)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    // 正文字号 / 字体改了：已经打开的阅读层立刻跟着变
    ref.listen<double>(
      readerFontScaleProvider,
      (_, _) => _refreshReaderStyle(),
    );
    ref.listen<FontSpec>(readingFontProvider, (_, _) => _refreshReaderStyle());
    ref.listen<ReaderWidth>(
      readerWidthProvider,
      (_, _) => _refreshReaderStyle(),
    );
    // 设置页切了译文样式/开关：已经打开的网页也立刻跟着变
    ref.listen<TranslationSettings>(settingsProvider, (_, next) {
      final host = _host;
      if (host == null) return;
      unawaited(() async {
        try {
          await host.runJavaScript(
            buildInstallJs(style: next.translationStyle),
          );
        } catch (_) {}
      }());
    });
    final translating = _translating;
    final hasTr = _hasTranslation;
    final hidden = _view == WebTrView.hidden;

    return PopScope(
      canPop: !_fullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _fullscreen) unawaited(_requestExitFullscreen());
      },
      child: Scaffold(
      backgroundColor: p.bg,
      appBar: _fullscreen ? null : AppBar(
        backgroundColor: p.bg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        titleSpacing: 0,
        title: Text(
          (_pageTitle?.isNotEmpty ?? false)
              ? _pageTitle!
              : (widget.title.isEmpty ? '网页' : widget.title),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        actions: [
          IconButton(
            tooltip: _reader ? '退出阅读模式' : '阅读模式',
            onPressed: _readerBusy ? null : _toggleReader,
            icon: _readerBusy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(
                    _reader
                        ? Icons.chrome_reader_mode_rounded
                        : Icons.chrome_reader_mode_outlined,
                    size: 20,
                    color: _reader ? p.accent : null,
                  ),
          ),
          IconButton(
            tooltip: translating
                ? '停止翻译'
                : (hasTr ? (hidden ? '显示译文' : '隐藏译文') : '翻译此页'),
            onPressed: _onTranslatePressed,
            icon: translating
                ? const Icon(Icons.stop_rounded, size: 20)
                : Icon(
                    Icons.translate_rounded,
                    size: 20,
                    color: hasTr && !hidden ? p.accent : null,
                  ),
          ),
          PopupMenuButton<String>(
            tooltip: '更多',
            icon: const Icon(Icons.more_vert_rounded, size: 20),
            onSelected: _onMenu,
            itemBuilder: (context) => [
              if (_failedUnits.isNotEmpty)
                _menuItem('retry_failed', '重试失败段落（${_failedUnits.length}）'),
              if (hasTr && !translating) _menuItem('resume', '继续翻译（滚动触发）'),
              if (hasTr) ...[
                _menuItem('retranslate', '重新翻译'),
                _menuItem('restore', '恢复原文（删掉译文）'),
                const PopupMenuDivider(),
              ],
              _menuItem('refresh', '刷新'),
              _menuItem('copy', '复制链接'),
              _menuItem('external', '在系统浏览器中打开'),
            ],
          ),
        ],
        bottom: (_loading || (translating && (_total > _done || _done == 0)))
            ? PreferredSize(
                preferredSize: const Size.fromHeight(2),
                child: LinearProgressIndicator(
                  minHeight: 2,
                  value: translating && _total > 0 ? _done / _total : null,
                ),
              )
            : null,
      ),
      body: Stack(
        children: [
          Column(
            children: [
              Visibility(
                visible: !_fullscreen,
                maintainState: true,
                child: Divider(height: 1, thickness: 1, color: p.border),
              ),
              Visibility(
                visible: !_fullscreen && (hasTr || translating),
                maintainState: true,
                child: hasTr || translating
                    ? TranslationViewBar(
                        selected: _view,
                        onChanged: (v) => _setView(v),
                      )
                    : const SizedBox.shrink(),
              ),
              Expanded(
                child: _host?.buildView(context) ?? const SizedBox.expand(),
              ),
            ],
          ),
          // Android 全屏视频：原生视图由 WebView 交出来，App 负责铺满显示
          if (_fullscreen && _fullscreenContent != null)
            Positioned.fill(child: _fullscreenContent!),
          // 桌面全屏时没有系统返回键，给一个退出按钮
          if (_fullscreen && !Platform.isAndroid && !Platform.isIOS)
            Positioned(
              top: 12,
              right: 12,
              child: Material(
                color: Colors.black.withValues(alpha: 0.55),
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => unawaited(_requestExitFullscreen()),
                  child: const Padding(
                    padding: EdgeInsets.all(8),
                    child: Icon(Icons.close_rounded, size: 20, color: Colors.white),
                  ),
                ),
              ),
            ),
          // 状态提示做成底部居中的轻浮层，不再占一整条横栏
          if (_message != null && !_fullscreen)
            Positioned(
              left: 16,
              right: 16,
              bottom: 16,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(14, 5, 5, 5),
                    decoration: BoxDecoration(
                      color: p.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: p.border),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: p.brightness == Brightness.dark
                                ? 0.35
                                : 0.10,
                          ),
                          blurRadius: 18,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Text(
                              _message!,
                              style: TextStyle(
                                fontSize: 12.5,
                                height: 1.4,
                                color: p.muted,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        TextButton(
                          onPressed: () =>
                              setState(() => _message = null),
                          style: TextButton.styleFrom(
                            minimumSize: const Size(44, 30),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            foregroundColor: p.muted,
                            visualDensity: VisualDensity.compact,
                          ),
                          child: const Text(
                            '知道了',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ],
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
