import 'dart:io';

import 'package:flutter/services.dart';

enum ShareResult {
  /// Android：已弹出系统分享面板
  shared,

  /// 桌面端：链接已复制到剪贴板
  copied,

  /// 没有可分享的链接
  noLink,
}

const _shareChannel = MethodChannel('modu/share');

/// 分享一篇文章：Android 走系统分享，桌面端复制链接。
Future<ShareResult> shareArticle({
  required String title,
  String? url,
  bool? androidOverride,
}) async {
  final link = (url ?? '').trim();
  final android = androidOverride ?? Platform.isAndroid;

  if (android) {
    final t = title.trim();
    final text = link.isEmpty
        ? t
        : (t.isEmpty ? link : '$t\n$link');
    if (text.isEmpty) return ShareResult.noLink;
    await _shareChannel.invokeMethod('shareText', {
      'text': text,
      'subject': t,
    });
    return ShareResult.shared;
  }

  if (link.isEmpty) return ShareResult.noLink;
  await Clipboard.setData(ClipboardData(text: link));
  return ShareResult.copied;
}
