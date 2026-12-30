import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

class ParsedFeed {
  ParsedFeed({required this.title, this.siteUrl, this.iconUrl, required this.items});
  final String title;
  final String? siteUrl;
  final String? iconUrl;
  final List<ParsedItem> items;
}

class ParsedItem {
  ParsedItem({
    required this.guid,
    required this.title,
    this.url,
    this.author,
    this.publishedAt,
    this.summaryHtml,
    this.contentHtml,
  });

  final String guid;
  final String title;
  final String? url;
  final String? author;
  final DateTime? publishedAt;
  final String? summaryHtml;

  /// feed 自带的正文（content:encoded / atom content），有时是全文
  final String? contentHtml;
}

class FeedFormatException implements Exception {
  FeedFormatException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 返回的是网页而不是订阅源（很常见：反爬页、登录页、跳转页）
bool looksLikeHtml(String body) {
  final head = body.trimLeft().toLowerCase();
  return head.startsWith('<!doctype html') || head.startsWith('<html');
}

/// 人机验证/风控页的特征。这种页面程序解不了，只能让用户去浏览器点一次。
bool looksLikeBotChallenge(String body) {
  final s = body.toLowerCase();
  return s.contains('are we human') ||
      s.contains('just a moment') ||
      s.contains('cf-browser-verification') ||
      s.contains('cf-chl') ||
      s.contains('attention required') ||
      s.contains('checking your browser') ||
      s.contains('/_labrador/');
}

String _escapeAttr(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

String? _youtubeIdFromUrl(String? raw) {
  if (raw == null) return null;
  final s = raw.trim();
  if (s.isEmpty) return null;
  final patterns = [
    RegExp(r'youtube\.com/(?:watch\?(?:[^#]*&)?v=|v/|embed/|shorts/)([A-Za-z0-9_-]{6,})'),
    RegExp(r'youtu\.be/([A-Za-z0-9_-]{6,})'),
  ];
  for (final re in patterns) {
    final m = re.firstMatch(s);
    if (m != null) return m.group(1);
  }
  return null;
}

String _youtubeIframeHtml(String id) =>
    '<iframe src="https://www.youtube.com/embed/${_escapeAttr(id)}" '
    'allow="autoplay; encrypted-media; picture-in-picture; fullscreen" '
    'allowfullscreen=""></iframe>';

String? _mediaDescriptionOf(XmlElement item) {
  for (final child in item.descendants.whereType<XmlElement>()) {
    if (child.localName == 'description' &&
        child.parent is XmlElement &&
        (child.parent as XmlElement).localName == 'group') {
      final t = child.innerText.trim();
      if (t.isNotEmpty) return t;
    }
  }
  return null;
}

String _plainToHtml(String text) {
  final escaped = text
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
  final paras = escaped
      .split(RegExp(r'\n\s*\n'))
      .map((p) => p.trim())
      .where((p) => p.isNotEmpty)
      .map((p) => '<p>${p.replaceAll('\n', '<br>')}</p>')
      .join('\n');
  return paras.isEmpty ? '<p>$escaped</p>' : paras;
}

/// 从 enclosure / media:content / media:group / media:thumbnail 里提取视频、音频，
/// 变成阅读页能识别的 `<video>` / `<audio>` HTML。纯播客源（只有 enclosure、
/// 没有 content:encoded）也能在阅读页里看到播放器。
String _mediaHtmlOf(XmlElement item) {
  final out = <String>[];
  final seen = <String, int>{};

  String? firstPoster(XmlElement el) {
    for (final child in el.descendants.whereType<XmlElement>()) {
      if (child.localName == 'thumbnail') {
        final u = child.getAttribute('url')?.trim();
        if (u != null && u.isNotEmpty) return u;
      }
    }
    return null;
  }

  void add(String? url, String? type, String? medium, String? poster) {
    final u = url?.trim();
    if (u == null || u.isEmpty) return;
    if (u.toLowerCase().startsWith('javascript:')) return;
    final t = (type ?? '').toLowerCase();
    final m = (medium ?? '').toLowerCase();
    final ytId = _youtubeIdFromUrl(u);
    final isYoutube = ytId != null;
    final isVideo = t.startsWith('video/') || m == 'video' || isYoutube;
    final isAudio = t.startsWith('audio/') || m == 'audio';
    if (!isVideo && !isAudio) return;
    if (isYoutube) {
      final key = 'yt|$ytId';
      if (!seen.containsKey(key)) {
        seen[key] = out.length;
        out.add(_youtubeIframeHtml(ytId));
      }
      return;
    }
    final key = '${isVideo ? 'v' : 'a'}|$u';
    final tag = isVideo ? 'video' : 'audio';
    final buf = StringBuffer('<$tag src="${_escapeAttr(u)}" controls=""');
    final hasPoster = isVideo && poster != null && poster.trim().isNotEmpty;
    if (hasPoster) {
      buf.write(' poster="${_escapeAttr(poster.trim())}"');
    }
    buf.write('></$tag>');
    final existing = seen[key];
    if (existing != null) {
      // enclosure 和 media:content 指向同一个视频时去重，但保留 media:thumbnail 的海报
      if (hasPoster && !out[existing].contains(' poster=')) {
        out[existing] = buf.toString();
      }
      return;
    }
    seen[key] = out.length;
    out.add(buf.toString());
  }

  void walk(XmlElement el) {
    final tag = el.localName;
    if (tag == 'item' || tag == 'entry') {
      for (final c in el.childElements) {
        walk(c);
      }
      return;
    }
    if (tag == 'enclosure') {
      add(
        el.getAttribute('url'),
        el.getAttribute('type'),
        el.getAttribute('medium'),
        firstPoster(el),
      );
      return;
    }
    if (tag == 'link') {
      final rel = (el.getAttribute('rel') ?? '').toLowerCase();
      final type = (el.getAttribute('type') ?? '').toLowerCase();
      if (rel == 'enclosure' &&
          (type.startsWith('video/') || type.startsWith('audio/'))) {
        add(el.getAttribute('href'), type, null, firstPoster(el));
      }
      return;
    }
    if (tag == 'content' || tag == 'group' || tag == 'thumbnail') {
      final url = el.getAttribute('url');
      if (tag == 'content' && url != null) {
        add(
          url,
          el.getAttribute('type'),
          el.getAttribute('medium'),
          firstPoster(el),
        );
      }
      for (final c in el.childElements) {
        walk(c);
      }
    }
  }

  walk(item);
  return out.join('\n');
}

String? _withMedia(String? html, String media) {
  if (media.isEmpty) return html;
  final base = html?.trim() ?? '';
  if (base.isEmpty) return media;
  return '$base\n$media';
}

/// 解析 RSS 2.0 / Atom / RSS 1.0(RDF) / JSON Feed。
/// 不引第三方解析库：格式差异其实很小，自己走一遍反而更可控
/// （尤其是碰到没写 xmlns 的野路子 feed）。
ParsedFeed parseFeed(String body, String feedUrl) {
  final trimmed = body.trimLeft();
  if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
    return _parseJsonFeed(body);
  }

  XmlDocument doc;
  try {
    doc = XmlDocument.parse(body);
  } on XmlException catch (e) {
    throw FeedFormatException('不是有效的 XML/JSON：${e.message}');
  }

  final root = doc.rootElement;
  final rootName = root.localName;

  if (rootName == 'feed') return _parseAtom(root, feedUrl);
  if (rootName == 'rss' || rootName == 'RDF') {
    return _parseRss(root, feedUrl);
  }
  // 有些站点直接把 channel 当根
  if (rootName == 'channel') return _parseRss(root, feedUrl);
  throw FeedFormatException('无法识别的 feed 格式：<$rootName>');
}

XmlElement? _child(XmlElement e, String name) {
  for (final c in e.childElements) {
    if (c.localName == name) return c;
  }
  return null;
}

Iterable<XmlElement> _children(XmlElement e, String name) =>
    e.childElements.where((c) => c.localName == name);

String? _text(XmlElement? e) {
  if (e == null) return null;
  final t = e.innerText.trim();
  return t.isEmpty ? null : t;
}

ParsedFeed _parseRss(XmlElement root, String feedUrl) {
  final channel = root.localName == 'channel' ? root : (_child(root, 'channel') ?? root);
  final title = _text(_child(channel, 'title')) ?? _hostOf(feedUrl);
  final siteUrl = _text(_child(channel, 'link'));
  final iconUrl = _imageUrl(channel);

  final itemNodes = <XmlElement>[
    ..._children(channel, 'item'),
    // RSS 1.0: items 和 channel 平级
    ...root.childElements.where((e) => e.localName == 'item'),
  ];

  final items = <ParsedItem>[];
  final seen = <String>{};
  for (final it in itemNodes) {
    final link = _text(_child(it, 'link')) ??
        _text(it.childElements.firstWhere(
          (e) => e.localName == 'link' && e.getAttribute('href') != null,
          orElse: () => XmlElement(XmlName.qualified('none')),
        ));
    final guidRaw = _text(_child(it, 'guid')) ?? link ?? _text(_child(it, 'title'));
    if (guidRaw == null) continue;
    if (!seen.add(guidRaw)) continue;

    final encoded = it.childElements
        .where((e) => e.localName == 'encoded')
        .map((e) => e.innerText)
        .firstOrNull;
    final media = _mediaHtmlOf(it);
    var summaryHtml = _text(_child(it, 'description')) ?? _text(_child(it, 'summary'));
    if (summaryHtml == null) {
      final mediaDesc = _mediaDescriptionOf(it);
      if (mediaDesc != null) summaryHtml = _plainToHtml(mediaDesc);
    }
    var contentHtml = encoded;
    if (media.isNotEmpty) {
      if (contentHtml != null && contentHtml.trim().isNotEmpty) {
        contentHtml = _withMedia(contentHtml, media);
      } else {
        contentHtml = _withMedia(summaryHtml, media);
      }
    }

    items.add(ParsedItem(
      guid: guidRaw,
      title: _text(_child(it, 'title')) ?? '',
      url: link,
      author: _text(_child(it, 'creator')) ??
          _text(_child(it, 'author')) ??
          _text(_child(it, 'name')),
      publishedAt: parseDate(_text(_child(it, 'pubDate')) ?? _text(_child(it, 'date'))),
      summaryHtml: summaryHtml,
      contentHtml: contentHtml,
    ));
  }

  return ParsedFeed(title: title, siteUrl: siteUrl, iconUrl: iconUrl, items: items);
}

ParsedFeed _parseAtom(XmlElement root, String feedUrl) {
  final title = _text(_child(root, 'title')) ?? _hostOf(feedUrl);
  String? siteUrl;
  String? iconUrl;
  for (final l in _children(root, 'link')) {
    final rel = l.getAttribute('rel');
    if (rel == null || rel == 'alternate') {
      siteUrl ??= l.getAttribute('href');
    }
  }
  iconUrl = _text(_child(root, 'icon')) ?? _text(_child(root, 'logo'));

  final items = <ParsedItem>[];
  final seen = <String>{};
  for (final e in _children(root, 'entry')) {
    String? link;
    for (final l in _children(e, 'link')) {
      final rel = l.getAttribute('rel');
      if (rel == null || rel == 'alternate') {
        link = l.getAttribute('href') ?? _text(l);
        if (link != null) break;
      }
    }
    final id = _text(_child(e, 'id')) ?? link;
    if (id == null || !seen.add(id)) continue;

    final contentEl = _child(e, 'content');
    final summaryEl = _child(e, 'summary');
    var media = _mediaHtmlOf(e);
    var summaryHtml = _text(summaryEl) ?? _text(contentEl);
    if (summaryHtml == null) {
      final mediaDesc = _mediaDescriptionOf(e);
      if (mediaDesc != null) summaryHtml = _plainToHtml(mediaDesc);
    }
    if (media.isEmpty) {
      // YouTube 官方 RSS 的 media:content 是 flash 播放页，或只给了 watch 链接
      final ytId = _youtubeIdFromUrl(link);
      if (ytId != null) media = _youtubeIframeHtml(ytId);
    }
    var contentHtml = _text(contentEl);
    if (media.isNotEmpty) {
      if (contentHtml != null && contentHtml.trim().isNotEmpty) {
        contentHtml = _withMedia(contentHtml, media);
      } else {
        contentHtml = _withMedia(summaryHtml, media);
      }
    }

    items.add(ParsedItem(
      guid: id,
      title: _text(_child(e, 'title')) ?? '',
      url: link,
      author: _child(e, 'author') == null ? null : _text(_child(_child(e, 'author')!, 'name')),
      publishedAt: parseDate(_text(_child(e, 'published')) ?? _text(_child(e, 'updated'))),
      summaryHtml: summaryHtml,
      contentHtml: contentHtml,
    ));
  }

  return ParsedFeed(title: title, siteUrl: siteUrl, iconUrl: iconUrl, items: items);
}

ParsedFeed _parseJsonFeed(String body) {
  final map = jsonDecode(body) as Map<String, dynamic>;
  final items = <ParsedItem>[];
  for (final raw in (map['items'] as List? ?? const [])) {
    final m = raw as Map<String, dynamic>;
    final id = (m['id'] ?? m['url']) as String?;
    if (id == null) continue;
    final mediaParts = <String>[];
    for (final att in (m['attachments'] as List? ?? const [])) {
      if (att is! Map) continue;
      final url = att['url'];
      final mime = (att['mime_type'] ?? '').toString().toLowerCase();
      if (url is! String || url.trim().isEmpty) continue;
      if (mime.startsWith('video/')) {
        mediaParts.add('<video src="${_escapeAttr(url.trim())}" controls=""></video>');
      } else if (mime.startsWith('audio/')) {
        mediaParts.add('<audio src="${_escapeAttr(url.trim())}" controls=""></audio>');
      }
    }
    final media = mediaParts.join('\n');
    final summaryHtml = (m['summary'] ?? m['content_text']) as String?;
    var contentHtml = m['content_html'] as String?;
    if (media.isNotEmpty) {
      contentHtml = (contentHtml != null && contentHtml.trim().isNotEmpty)
          ? _withMedia(contentHtml, media)
          : _withMedia(summaryHtml, media);
    }
    items.add(ParsedItem(
      guid: id,
      title: (m['title'] ?? '') as String,
      url: m['url'] as String?,
      author: (m['authors'] as List?)?.isNotEmpty == true
          ? ((m['authors'] as List).first as Map)['name'] as String?
          : (m['author'] as Map?)?['name'] as String?,
      publishedAt: parseDate(m['date_published'] as String?),
      summaryHtml: summaryHtml,
      contentHtml: contentHtml,
    ));
  }
  return ParsedFeed(
    title: (map['title'] ?? _hostOf((map['home_page_url'] ?? '') as String)) as String,
    siteUrl: map['home_page_url'] as String?,
    iconUrl: map['icon'] as String?,
    items: items,
  );
}

String? _imageUrl(XmlElement channel) {
  final img = _child(channel, 'image');
  if (img != null) {
    final url = _text(_child(img, 'url'));
    if (url != null) return url;
  }
  for (final itunes in channel.childElements) {
    if (itunes.localName == 'image') {
      final href = itunes.getAttribute('href');
      if (href != null) return href;
    }
  }
  return null;
}

String _hostOf(String url) => Uri.tryParse(url)?.host ?? 'Feed';

const _months = {
  'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6,
  'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
};

/// Dart 的 DateTime.parse 不吃 RFC 822（RSS pubDate 的标准格式），补一个手写解析
DateTime? parseDate(String? raw) {
  if (raw == null) return null;
  final s = raw.trim();
  if (s.isEmpty) return null;

  final iso = DateTime.tryParse(s);
  if (iso != null) return iso.toLocal();

  // Tue, 03 Jun 2009 05:38:00 GMT  /  03 Jun 2009 05:38:00 +0800
  final m = RegExp(
    r'(\d{1,2})\s+([A-Za-z]{3})[a-z]*\s+(\d{2,4})\s+(\d{1,2}):(\d{2})(?::(\d{2}))?\s*([+-]\d{2}:?\d{2}|[A-Z]{2,4})?',
  ).firstMatch(s);
  if (m != null) {
    final month = _months[m.group(2)!.toLowerCase()];
    if (month != null) {
      var year = int.parse(m.group(3)!);
      if (year < 100) year += year < 70 ? 2000 : 1900;
      final dt = DateTime.utc(
        year,
        month,
        int.parse(m.group(1)!),
        int.parse(m.group(4)!),
        int.parse(m.group(5)!),
        int.tryParse(m.group(6) ?? '') ?? 0,
      );
      final tz = m.group(7);
      if (tz != null && (tz.startsWith('+') || tz.startsWith('-'))) {
        final sign = tz.startsWith('-') ? -1 : 1;
        final digits = tz.substring(1).replaceAll(':', '');
        final hours = int.tryParse(digits.substring(0, 2)) ?? 0;
        final mins = digits.length >= 4 ? int.tryParse(digits.substring(2, 4)) ?? 0 : 0;
        return dt.subtract(Duration(minutes: sign * (hours * 60 + mins))).toLocal();
      }
      return dt.toLocal();
    }
  }

  final unix = int.tryParse(s);
  if (unix != null && unix > 1000000000) {
    return DateTime.fromMillisecondsSinceEpoch(
      unix > 100000000000 ? unix : unix * 1000,
    );
  }
  return null;
}

/// http 包在缺少 charset 时按 latin1 解码，中文 feed 会全变乱码。自己来。
String decodeBody(http.Response res) {
  final ct = res.headers['content-type'] ?? '';
  final m = RegExp(r'charset=([\w-]+)', caseSensitive: false).firstMatch(ct);
  final declared = m?.group(1)?.toLowerCase();
  if (declared != null && declared != 'utf-8' && declared != 'utf8') {
    try {
      return utf8.decode(res.bodyBytes); // 绝大多数声明 gbk 的其实是误标
    } catch (_) {}
  }
  final xmlDecl = RegExp(r'''encoding=["']([\w-]+)["']''')
      .firstMatch(utf8.decode(res.bodyBytes.take(200).toList(), allowMalformed: true))
      ?.group(1)
      ?.toLowerCase();
  if (xmlDecl != null && xmlDecl != 'utf-8' && xmlDecl != 'utf8') {
    try {
      return utf8.decode(res.bodyBytes);
    } catch (_) {}
  }
  return utf8.decode(res.bodyBytes, allowMalformed: true);
}
