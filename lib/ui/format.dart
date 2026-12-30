import 'package:material_ui/material_ui.dart';

import '../services/feed_icon_cache.dart';

String stripHtml(String? html) {
  if (html == null) return '';
  return html
      .replaceAll(RegExp(r'<(script|style)[^>]*>.*?</\1>', dotAll: true, caseSensitive: false), ' ')
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}

String relativeTime(DateTime dt) {
  final diff = DateTime.now().difference(dt);
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  if (diff.inDays == 1) return '昨天';
  if (diff.inDays < 7) return '${diff.inDays} 天前';
  final now = DateTime.now();
  if (dt.year == now.year) return '${dt.month}月${dt.day}日';
  return '${dt.year}年${dt.month}月${dt.day}日';
}

String dateLine(DateTime dt) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${dt.year}-${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
}

/// feed 图标：拿不到就用首字母色块，避免一堆破图占位。
///
/// 图标走 [FeedIconCache]：抓到的字节会落盘，下次启动不再联网；
/// 没声明图标地址的订阅会按站点自动找 apple-touch-icon / favicon。
class FeedAvatar extends StatelessWidget {
  const FeedAvatar({
    super.key,
    required this.url,
    required this.title,
    this.siteUrl,
    this.size = 18,
  });

  final String? url;
  final String title;

  /// 站点地址：没有 iconUrl 时靠它猜图标
  final String? siteUrl;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = title.trim();
    final letter = t.isEmpty ? '?' : t.substring(0, 1).toUpperCase();
    final fallback = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: _colorFor(title),
        borderRadius: BorderRadius.circular(size * 0.28),
      ),
      child: Text(
        letter,
        style: TextStyle(
          fontSize: size * 0.58,
          height: 1,
          fontWeight: FontWeight.w600,
          color: Colors.white,
        ),
      ),
    );

    final urls = FeedIconCache.candidatesFor(iconUrl: url, siteUrl: siteUrl);
    if (urls.isEmpty) return fallback;

    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.28),
      // 首字母垫在下面：图标还在读盘/联网时不会闪一块空白
      child: Stack(
        alignment: Alignment.center,
        children: [
          fallback,
          Image(
            image: CachedFeedIcon(
              seed: FeedIconCache.seedFor(iconUrl: url, siteUrl: siteUrl, title: title),
              urls: urls,
              referer: FeedIconCache.refererFor(iconUrl: url, siteUrl: siteUrl),
              siteUrl: siteUrl,
            ),
            width: size,
            height: size,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => fallback,
          ),
        ],
      ),
    );
  }

  static Color _colorFor(String s) {
    var h = 0;
    for (final c in s.codeUnits) {
      h = (h * 31 + c) & 0xffffff;
    }
    const palette = [
      Color(0xFF525252), Color(0xFF5C5C5C), Color(0xFF666666),
      Color(0xFF4A4A4A), Color(0xFF6E6E6E), Color(0xFF555555),
    ];
    return palette[h % palette.length];
  }
}
