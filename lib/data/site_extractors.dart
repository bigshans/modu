import 'dart:convert';

import '../services/net.dart';
import 'readability.dart';

/// 站点专用提取器：页面本身是 SPA（HTML 里只有 loading 骨架）时，
/// 直接调它的内容接口拿正文，再交给通用的 Defuddle 提取流程。
///
/// 目前支持：
/// - 米游社文章 `https://www.miyoushe.com/<game>/article/<post_id>`
Future<ExtractedArticle?> fetchSiteSpecificArticle(
  Uri uri, {
  ProxyMode mode = ProxyMode.auto,
}) async {
  final id = miyoushePostId(uri);
  if (id != null) return _fetchMiyoushe(id, uri, mode: mode);
  return null;
}

String? miyoushePostId(Uri uri) {
  final host = uri.host.toLowerCase();
  if (host != 'miyoushe.com' && !host.endsWith('.miyoushe.com')) return null;
  final m = RegExp(r'/(?:article|post)/(\d+)').firstMatch(uri.path);
  return m?.group(1);
}

Future<ExtractedArticle?> _fetchMiyoushe(
  String postId,
  Uri pageUri, {
  ProxyMode mode = ProxyMode.auto,
}) async {
  final api = Uri.https('bbs-api.miyoushe.com', '/post/wapi/getPostFull', {
    'post_id': postId,
  });
  final res = await Net.withFallback(
    (c) => c.get(api, headers: {
      'User-Agent': kUserAgent,
      'Referer': pageUri.toString(),
      'Accept': 'application/json, text/plain, */*',
    }).timeout(const Duration(seconds: 20)),
    uri: api,
    mode: mode,
  );
  if (res.statusCode != 200) return null;
  final body = utf8.decode(res.bodyBytes, allowMalformed: true);
  final html = buildMiyousheArticleHtml(body);
  if (html == null) return null;
  final article = extractReadable(html, url: pageUri.toString());
  if (article.blocks.isEmpty) return null;
  return article;
}

String _esc(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

String _paragraphs(String text) {
  final buf = StringBuffer();
  for (final chunk in text.split(RegExp(r'\n+'))) {
    final t = chunk.trim();
    if (t.isEmpty) continue;
    buf.write('<p>${_esc(t)}</p>');
  }
  return buf.toString();
}

String _imgTag(String url) =>
    '<p><img src="${_esc(url)}" alt=""/></p>';

/// 把米游社 getPostFull 的 JSON 响应转成文章 HTML。
///
/// 格式细节：
/// - `post.content` 可能是 JSON 字符串（`{describe, imgs}`）或普通文本；
/// - `post.structured_content` 是 Quill Delta 风格的 `[{insert: ...}]`；
/// - 正文里的图片也可能只出现在 `post.images` / `image_list`。
String? buildMiyousheArticleHtml(String body) {
  dynamic decoded;
  try {
    decoded = jsonDecode(body);
  } catch (_) {
    return null;
  }
  if (decoded is! Map) return null;
  final data = decoded['data'];
  if (data is! Map) return null;
  final postWrap = data['post'];
  if (postWrap is! Map) return null;
  final post = postWrap['post'] is Map ? postWrap['post'] as Map : postWrap;

  final subject = (post['subject'] ?? '').toString().trim();
  final contentRaw = post['content'];
  final seenImages = <String>{};
  final parts = <String>[];
  final images = <String>[];

  void addImage(String? url) {
    final u = url?.trim();
    if (u == null || u.isEmpty) return;
    if (!u.startsWith('http://') && !u.startsWith('https://')) return;
    if (!seenImages.add(u)) return;
    images.add(u);
  }

  // 1) Quill Delta（structured_content）
  var usedStructured = false;
  final structuredRaw = post['structured_content'];
  if (structuredRaw is String && structuredRaw.trim().isNotEmpty) {
    try {
      final ops = jsonDecode(structuredRaw);
      if (ops is List && ops.isNotEmpty) {
        final buf = StringBuffer();
        final text = StringBuffer();
        void flushText() {
          if (text.isEmpty) return;
          buf.write(_paragraphs(text.toString()));
          text.clear();
        }

        for (final op in ops) {
          if (op is! Map) continue;
          final insert = op['insert'];
          if (insert is String) {
            final segments = insert.split('\n');
            for (var i = 0; i < segments.length; i++) {
              text.write(segments[i]);
              if (i < segments.length - 1) flushText();
            }
          } else if (insert is Map) {
            final img = insert['image'] ?? insert['img'];
            if (img is String) {
              flushText();
              addImage(img);
              buf.write(_imgTag(img));
            } else if (insert['mention'] is String) {
              text.write('@${insert['mention']}');
            } else if (insert['text'] is String) {
              text.write(insert['text']);
            }
          }
        }
        flushText();
        final rendered = buf.toString().trim();
        if (rendered.isNotEmpty) {
          parts.add(rendered);
          usedStructured = true;
        }
      }
    } catch (_) {}
  }

  // 2) content：JSON（{describe, imgs}）或纯文本/HTML
  if (contentRaw is String && contentRaw.trim().isNotEmpty) {
    var handled = false;
    try {
      final c = jsonDecode(contentRaw);
      if (c is Map) {
        handled = true;
        if (!usedStructured) {
          final describe = (c['describe'] ?? c['text'] ?? '').toString().trim();
          if (describe.isNotEmpty) parts.add(_paragraphs(describe));
        }
        for (final key in const ['imgs', 'images']) {
          final list = c[key];
          if (list is List) {
            for (final it in list) {
              if (it is String) {
                addImage(it);
                parts.add(_imgTag(it));
              }
            }
          }
        }
      }
    } catch (_) {}

    if (!handled && !usedStructured) {
      final raw = contentRaw.trim();
      if (raw.startsWith('<')) {
        parts.add(raw);
      } else {
        parts.add(_paragraphs(raw));
      }
    }
  }

  // 3) 兜底：post.images / image_list
  void addImagesFromList(dynamic list) {
    if (list is! List) return;
    for (final it in list) {
      if (it is String) {
        addImage(it);
        parts.add(_imgTag(it));
      } else if (it is Map) {
        final u = (it['url'] ?? it['img'] ?? '').toString();
        if (u.trim().isEmpty) continue;
        addImage(u);
        parts.add(_imgTag(u));
      }
    }
  }

  if (parts.isEmpty) {
    addImagesFromList(post['images']);
    addImagesFromList(data['image_list'] ?? postWrap['image_list']);
  }

  if (parts.isEmpty) return null;

  final author = postWrap['user'] is Map
      ? (postWrap['user'] as Map)['nickname']?.toString() ?? ''
      : '';
  final buf = StringBuffer('<!doctype html><html><head>');
  buf.write('<meta charset="utf-8">');
  buf.write('<title>${_esc(subject)}</title>');
  if (author.trim().isNotEmpty) {
    buf.write('<meta name="author" content="${_esc(author.trim())}">');
  }
  buf.write('</head><body><article class="post-content">');
  if (subject.isNotEmpty) buf.write('<h1>${_esc(subject)}</h1>');
  buf.write(parts.join('\n'));
  buf.write('</article></body></html>');
  return buf.toString();
}
