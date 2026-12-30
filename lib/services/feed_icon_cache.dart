import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'image_url.dart';
import 'net.dart';

/// 订阅图标的磁盘缓存。
///
/// 图标很小但地址很脆：`/favicon.ico` 403/404 是常态（少数派、阮一峰都这样），
/// 每次进列表重新请求既慢又白费流量，所以这里做两件事：
///
/// 1. 成功的字节直接落盘，下次启动读文件，不再联网；
/// 2. 一个订阅备几个候选地址（声明的图标 → apple-touch-icon → favicon），
///    第一个能解码成图片的胜出，失败页（403 的 HTML）不会被当成图标缓存下来。
///
/// 订阅换了图标地址时 key 会变，旧文件由 [sweep] 顺手清掉。
class FeedIconCache {
  FeedIconCache._();

  static const _dirName = 'feed_icons';

  static Directory? _dir;
  static bool _dirFailed = false;

  /// 本次运行已经拿到的字节（省掉重复读盘）
  static final _memory = <String, Uint8List>{};

  /// 本次运行确认拿不到的，别每次 rebuild 都再试一遍
  static final _missing = <String>{};

  static final _inflight = <String, Future<Uint8List?>>{};

  /// 单个图标的体积上限：bilibili 头像 1MB 上下，再大就不是图标了
  static const _maxBytes = 4 * 1024 * 1024;

  /// 缓存 key。优先用订阅声明的图标地址（地址变了图标就该重新取），
  /// 没有声明地址时退到站点源，最后才用标题。
  static String seedFor({String? iconUrl, String? siteUrl, String? title}) {
    final declared = (iconUrl ?? '').trim();
    if (declared.isNotEmpty) return _hash(declared);
    final origin = _originOf(siteUrl);
    if (origin != null) return _hash(origin);
    return _hash((title ?? '').trim());
  }

  /// 候选地址，按「最可能对」排序
  static List<String> candidatesFor({String? iconUrl, String? siteUrl}) {
    final out = <String>[];
    void add(String? raw) {
      final url = normalizeImageUrl(raw ?? '');
      if (url.isEmpty || !url.contains('://')) return;
      if (!out.contains(url)) out.add(url);
    }

    add(iconUrl);
    final origin = _originOf(siteUrl);
    if (origin != null) {
      // 大图标优先：正文字号下 favicon 常常糊成一团
      add('$origin/apple-touch-icon.png');
      add('$origin/apple-touch-icon-precomposed.png');
      add('$origin/favicon.png');
      add('$origin/favicon.ico');
    }
    return out;
  }

  /// 站点根地址，拿来做 Referer（有些 CDN 不带就 403）
  static String? refererFor({String? iconUrl, String? siteUrl}) {
    final origin = _originOf(siteUrl);
    if (origin != null) return origin;
    return _originOf(iconUrl);
  }

  /// 取图标字节：内存 → 磁盘 → 逐个候选地址联网 → 站点首页声明的图标
  static Future<Uint8List?> load(
    String seed,
    List<String> urls, {
    String? referer,
    String? siteUrl,
  }) {
    final hit = _memory[seed];
    if (hit != null) return Future.value(hit);
    if (_missing.contains(seed)) return Future.value(null);
    return _inflight[seed] ??= _load(seed, urls, referer, siteUrl).whenComplete(
      () {
        _inflight.remove(seed);
      },
    );
  }

  static Future<Uint8List?> _load(
    String seed,
    List<String> urls,
    String? referer,
    String? siteUrl,
  ) async {
    // 1. 磁盘缓存
    final file = await _fileFor(seed);
    if (file != null && await file.exists()) {
      try {
        final bytes = await file.readAsBytes();
        if (_looksLikeImage(bytes)) {
          _memory[seed] = bytes;
          return bytes;
        }
        await file.delete(); // 上次写坏的（半截文件、403 页面）
      } catch (_) {
        // 读不了就当没有，继续联网
      }
    }

    // 2. 逐个候选地址试
    final headers = <String, String>{
      if (referer != null && referer.isNotEmpty) 'Referer': referer,
    };

    Future<Uint8List?> tryUrl(String url) async {
      final uri = Uri.tryParse(url);
      if (uri == null) return null;
      try {
        final bytes = await Net.fetchBytes(uri, headers: headers);
        if (bytes.isEmpty || bytes.length > _maxBytes) return null;
        return _looksLikeImage(bytes) ? bytes : null;
      } catch (_) {
        return null;
      }
    }

    var bytes = await _firstHit(urls, tryUrl);
    // 3. 常见路径都不行（favicon 403、图标放在 CDN）：读首页里的 <link rel=icon>
    if (bytes == null && siteUrl != null) {
      bytes = await _firstHit(
        await _discoverFromHtml(siteUrl, headers),
        tryUrl,
      );
    }

    if (bytes == null) {
      _missing.add(seed);
      return null;
    }
    _memory[seed] = bytes;
    unawaited(_write(file, bytes));
    return bytes;
  }

  static Future<Uint8List?> _firstHit(
    List<String> urls,
    Future<Uint8List?> Function(String url) tryUrl,
  ) async {
    for (final url in urls) {
      final bytes = await tryUrl(url);
      if (bytes != null) return bytes;
    }
    return null;
  }

  /// 站点首页里声明的图标地址。很多站把 favicon 放在 CDN 上，
  /// 光猜 `/favicon.ico` 永远猜不到。
  static Future<List<String>> _discoverFromHtml(
    String siteUrl,
    Map<String, String> headers,
  ) async {
    final page = Uri.tryParse(siteUrl);
    if (page == null || page.host.isEmpty) return const [];
    try {
      final raw = await Net.fetchBytes(page, headers: headers);
      if (raw.isEmpty || raw.length > 2 * 1024 * 1024) return const [];
      final html = utf8.decode(raw, allowMalformed: true);
      final out = <String>[];
      final tagRe = RegExp(r'<link\b[^>]*>', caseSensitive: false);
      final relRe = RegExp(
        r'''rel\s*=\s*["']?[^"'>]*icon''',
        caseSensitive: false,
      );
      final hrefRe = RegExp(
        r'''href\s*=\s*["']([^"']+)["']''',
        caseSensitive: false,
      );
      for (final m in tagRe.allMatches(html)) {
        final tag = m.group(0)!;
        if (!relRe.hasMatch(tag)) continue;
        final href = hrefRe.firstMatch(tag)?.group(1);
        if (href == null) continue;
        final resolved = page.resolve(unescapeHtml(href)).toString();
        if (!out.contains(resolved)) out.add(resolved);
        if (out.length >= 4) break;
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// 缓存占用的磁盘空间，设置页用
  static Future<int> diskUsage() async {
    final dir = await _ensureDir();
    if (dir == null) return 0;
    var total = 0;
    try {
      await for (final e in dir.list()) {
        if (e is! File) continue;
        try {
          total += await e.length();
        } catch (_) {}
      }
    } catch (_) {}
    return total;
  }

  static Future<void> clear() async {
    _memory.clear();
    _missing.clear();
    final dir = await _ensureDir();
    if (dir == null) return;
    try {
      await for (final e in dir.list()) {
        if (e is File) {
          try {
            await e.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  /// 清理不再属于任何订阅的图标文件
  static Future<void> sweep(Iterable<String> keepSeeds) async {
    final dir = await _ensureDir();
    if (dir == null) return;
    final keep = {for (final s in keepSeeds) '$s.img'};
    try {
      await for (final e in dir.list()) {
        if (e is! File) continue;
        if (keep.contains(p.basename(e.path))) continue;
        try {
          await e.delete();
        } catch (_) {}
      }
    } catch (_) {}
  }

  // ------------------------------------------------------------- 内部

  static String _hash(String value) =>
      sha1.convert(utf8.encode(value)).toString().substring(0, 32);

  static String? _originOf(String? url) {
    final uri = Uri.tryParse((url ?? '').trim());
    if (uri == null || uri.host.isEmpty) return null;
    return '${uri.scheme}://${uri.host}';
  }

  static Future<Directory?> _ensureDir() async {
    if (_dir != null) return _dir;
    if (_dirFailed) return null;
    try {
      final base = await getApplicationSupportDirectory();
      final dir = Directory(p.join(base.path, _dirName));
      await dir.create(recursive: true);
      return _dir = dir;
    } catch (_) {
      // 拿不到可写目录（比如后台隔离里）就只走内存
      _dirFailed = true;
      return null;
    }
  }

  static Future<File?> _fileFor(String seed) async {
    final dir = await _ensureDir();
    if (dir == null) return null;
    return File(p.join(dir.path, '$seed.img'));
  }

  static Future<void> _write(File? file, Uint8List bytes) async {
    if (file == null) return;
    final tmp = File('${file.path}.tmp');
    try {
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
    } catch (_) {
      try {
        await tmp.delete();
      } catch (_) {}
    }
  }

  /// 只认真正的图片字节，避免把 403 的 HTML 缓存成图标
  static bool _looksLikeImage(Uint8List b) {
    if (b.length < 4) return false;
    if (_startsWith(b, [0x89, 0x50, 0x4E, 0x47])) return true; // PNG
    if (_startsWith(b, [0xFF, 0xD8])) return true; // JPEG
    if (_startsWith(b, [0x47, 0x49, 0x46])) return true; // GIF
    if (_startsWith(b, [0x42, 0x4D])) return true; // BMP
    if (_startsWith(b, [0x00, 0x00, 0x01, 0x00])) return true; // ICO
    // WEBP: RIFF....WEBP
    if (_startsWith(b, [0x52, 0x49, 0x46, 0x46]) &&
        _startsWith(b.sublist(8), [0x57, 0x45, 0x42, 0x50])) {
      return true;
    }
    return false;
  }

  static bool _startsWith(Uint8List b, List<int> prefix) {
    if (b.length < prefix.length) return false;
    for (var i = 0; i < prefix.length; i++) {
      if (b[i] != prefix[i]) return false;
    }
    return true;
  }
}

/// 走 [FeedIconCache] 的图片 Provider。
///
/// 用 Provider 而不是 `Image.memory`：Flutter 的 ImageCache 按 Provider 相等性
/// 缓存解码结果，同一图标在侧栏 / 订阅管理 / 拖拽浮层出现多次只解码一次。
@immutable
class CachedFeedIcon extends ImageProvider<CachedFeedIcon> {
  const CachedFeedIcon({
    required this.seed,
    required this.urls,
    this.referer,
    this.siteUrl,
  });

  final String seed;
  final List<String> urls;
  final String? referer;

  /// 候选地址全挂了时，从站点首页里找 <link rel=icon>
  final String? siteUrl;

  @override
  Future<CachedFeedIcon> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<CachedFeedIcon>(this);

  @override
  ImageStreamCompleter loadImage(
    CachedFeedIcon key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _load(key, decode),
      scale: 1.0,
      debugLabel: key.urls.isEmpty ? key.seed : key.urls.first,
    );
  }

  Future<ui.Codec> _load(
    CachedFeedIcon key,
    ImageDecoderCallback decode,
  ) async {
    final bytes = await FeedIconCache.load(
      key.seed,
      key.urls,
      referer: key.referer,
      siteUrl: key.siteUrl,
    );
    if (bytes == null || bytes.isEmpty) {
      throw StateError('订阅图标加载失败');
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buffer);
  }

  @override
  bool operator ==(Object other) =>
      other is CachedFeedIcon && other.seed == seed;

  @override
  int get hashCode => seed.hashCode;

  @override
  String toString() => 'CachedFeedIcon("$seed")';
}
