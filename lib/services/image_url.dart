/// 图片地址清洗。
///
/// 踩过两个坑：
/// 1. 正文里的 `<img src="...&amp;...">` 取出来时没有解码实体，
///    带参数的图床地址会变成 `?a=1&amp;b=2`，服务端解析不出签名 → 403
/// 2. 知乎导出的正文里是带签名的临时地址（`auth_key` / `expiration`），
///    过期以后必然 403；换成公开形态 `pic1.zhimg.com/v2-<hash>_720w.jpg` 就能取
library;

/// HTML 实体反解（够用版：只处理属性值里会出现的几个）
String unescapeHtml(String s) {
  if (!s.contains('&')) return s;
  return s
      .replaceAll('&amp;', '&')
      .replaceAll('&#38;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>');
}

/// 把会过期的图床地址换成长期可用的形态
String normalizeImageUrl(String raw) {
  final url = unescapeHtml(raw.trim());
  final uri = Uri.tryParse(url);
  if (uri == null) return url;

  // 知乎：/v2-<hash>~resize:1440:q75.png?auth_key=...&expiration=...
  // → https://pic1.zhimg.com/v2-<hash>_720w.jpg
  if (uri.host.endsWith('zhimg.com')) {
    final signed = uri.queryParameters.containsKey('auth_key') ||
        uri.queryParameters.containsKey('expiration');
    if (signed) {
      final m = RegExp(r'v2-[0-9a-zA-Z]+').firstMatch(uri.path);
      if (m != null) return 'https://pic1.zhimg.com/${m.group(0)}_720w.jpg';
    }
  }
  return url;
}
