import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/opml.dart' as opml;
import '../state/providers.dart';
import 'notice.dart';

/// 按扩展名过滤。GTK 这边走的是 glob 匹配（*.opml / *.xml），
/// 不依赖 mime 类型——OPML 文件常被识别成 text/html，按 mime 过滤反而会隐藏文件。
const _opmlTypes = [
  // 扩展名走 gtk_file_filter_add_pattern，mime 作为兜底（少数导出工具不给 .opml 后缀）
  XTypeGroup(
    label: 'OPML',
    extensions: ['opml', 'xml'],
    mimeTypes: ['text/x-opml', 'application/xml', 'text/xml'],
  ),
];

void _toast(ScaffoldMessengerState? messenger, String msg) {
  showNoticeFrom(messenger, msg, duration: const Duration(seconds: 4));
}

/// 从别的阅读器导出的 OPML 一键搬过来：文件夹结构保留，
/// 已有的源跳过，导入完在后台自动拉一遍内容。
///
/// 注意只用 [ScaffoldMessengerState]，不碰 BuildContext：
/// 这个函数经常在弹窗被 pop 之后调用，那时候 context 已经失效了。
Future<void> importOpml(WidgetRef ref, {ScaffoldMessengerState? messenger}) async {
  // 先把要用的 provider 全取出来：文件对话框一弹，调用方可能已经销毁了
  final db = ref.read(dbProvider);
  final feedsNotifier = ref.read(feedsProvider.notifier);
  final articlesNotifier = ref.read(articlesProvider.notifier);
  final syncNotifier = ref.read(syncProvider.notifier);

  String raw;
  try {
    final file = await openFile(acceptedTypeGroups: _opmlTypes);
    if (file == null) return;
    raw = await _readText(file);
  } catch (e) {
    _toast(messenger, '读不了这个文件：$e');
    return;
  }

  opml.OpmlDocument doc;
  try {
    doc = opml.parseOpml(raw);
  } on opml.OpmlFormatException catch (e) {
    _toast(messenger, '$e');
    return;
  } catch (e) {
    _toast(messenger, '解析失败：$e');
    return;
  }

  if (doc.entries.isEmpty) {
    _toast(messenger, '这个 OPML 里没有订阅');
    return;
  }

  opml.ImportResult result;
  try {
    result = opml.importOpmlEntries(db, doc.entries);
  } catch (e) {
    _toast(messenger, '导入失败：$e');
    return;
  }

  feedsNotifier.reload();
  articlesNotifier.reload();

  _toast(
    messenger,
    switch ((result.added, result.skipped)) {
      (0, _) => '这些订阅都已经加过了',
      (_, 0) => '导入 ${result.added} 个订阅，正在后台更新…',
      (_, _) => '导入 ${result.added} 个订阅（${result.skipped} 个已存在），正在后台更新…',
    },
  );

  if (result.added > 0) {
    // 不阻塞界面，进度在侧栏和图标的转圈上
    unawaited(syncNotifier.refreshScope());
  }
}

/// 导出成 OPML 文件，用作备份或迁移到别的阅读器
Future<void> exportOpml(WidgetRef ref, {ScaffoldMessengerState? messenger}) async {
  final feeds = ref.read(dbProvider).feeds();
  if (feeds.isEmpty) {
    _toast(messenger, '还没有订阅可以导出');
    return;
  }

  try {
    final location = await getSaveLocation(
      suggestedName: 'modu-subscriptions.opml',
      acceptedTypeGroups: _opmlTypes,
    );
    if (location == null) return;
    await File(location.path).writeAsString(opml.exportOpml(feeds));
    _toast(messenger, '已导出 ${feeds.length} 个订阅');
  } catch (e) {
    _toast(messenger, '导出失败：$e');
  }
}

Future<String> _readText(XFile file) async =>
    opml.decodeOpmlBytes(await file.readAsBytes());
