import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/models.dart';
import '../services/share.dart';
import 'notice.dart';

/// 分享文章链接并给明确提示：列表右键菜单和阅读页「更多」菜单共用一套，
/// 免得两处提示文案/行为改漏一边。
Future<void> shareArticleWithNotice(BuildContext context, Article a) async {
  final result = await shareArticle(title: a.title, url: a.url);
  if (!context.mounted) return;
  switch (result) {
    case ShareResult.copied:
      showNotice(context, '链接已复制', duration: const Duration(seconds: 2));
    case ShareResult.noLink:
      showNotice(context, '这篇文章没有链接可分享', error: true);
    case ShareResult.shared:
      break;
  }
}

/// 用外部默认浏览器打开链接；解析不了就静默忽略。
Future<void> openInExternalBrowser(String? url) async {
  final uri = Uri.tryParse(url ?? '');
  if (uri == null) return;
  await launchUrl(uri, mode: LaunchMode.externalApplication);
}
