import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui/forui.dart';

import '../data/models.dart';
import '../services/ai_summary.dart';
import '../services/rsshub.dart';
import '../state/providers.dart';
import '../theme.dart';
import 'folder_actions.dart';
import 'feed_options_editor.dart';
import 'folder_picker.dart';
import 'rsshub_route_panel.dart';
import 'motion.dart';
import 'notice.dart';

/// 编辑订阅：名称、地址、所在文件夹。地址改了不会动已经收到的文章。
Future<void> showEditFeedDialog(
  BuildContext context,
  WidgetRef ref,
  Feed feed,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final saved = await showFDialog<bool>(
    context: context,
    useSafeArea: true,
    builder: (context, style, animation) =>
        _EditFeedDialog(feed: feed, animation: animation),
  );
  if (saved != true) return;
  ref.read(feedsProvider.notifier).reload();
  ref.invalidate(articlesProvider);
  showNoticeFrom(messenger, '已保存', duration: const Duration(seconds: 2));
}

class _EditFeedDialog extends ConsumerStatefulWidget {
  const _EditFeedDialog({required this.feed, this.animation});
  final Feed feed;

  /// Forui 弹窗的入场/退场动画，由 [showFDialog] 传入。
  final Animation<double>? animation;

  @override
  ConsumerState<_EditFeedDialog> createState() => _EditFeedDialogState();
}

class _EditFeedDialogState extends ConsumerState<_EditFeedDialog> {
  late final TextEditingController _title = TextEditingController(
    text: widget.feed.title,
  );
  late final TextEditingController _url = TextEditingController(
    text: widget.feed.url,
  );
  String? _folder;
  String? _error;
  bool _aiBusy = false;
  String? _aiHint;
  String? _aiSuggestedFolder;
  String? _aiNewFolder;

  /// 订阅的各类可选项：新增和编辑共用同一套编辑器
  late FeedOptions _options = FeedOptions.fromFeed(widget.feed);

  String? get _rsshubRoute => widget.feed.rsshubBase == null
      ? null
      : RssHub.routeOfFeedUrl(widget.feed.url, widget.feed.rsshubBase);

  @override
  void initState() {
    super.initState();
    final f = widget.feed.folder;
    _folder = (f == null || f.isEmpty) ? null : f;
  }

  @override
  void dispose() {
    _title.dispose();
    _url.dispose();
    super.dispose();
  }

  void _acceptAiSuggestedFolder() {
    final name = _aiSuggestedFolder;
    if (name == null || name.isEmpty) return;
    setState(() {
      _folder = name;
      _aiSuggestedFolder = null;
      _aiNewFolder = null;
      _aiHint = '已选择「$name」';
    });
  }

  Future<void> _acceptAiNewFolder() async {
    final name = _aiNewFolder;
    if (name == null || name.isEmpty) return;
    createFolder(ref, name);
    if (!mounted) return;
    setState(() {
      _folder = name;
      _aiSuggestedFolder = null;
      _aiNewFolder = null;
      _aiHint = '已新建并选中「$name」';
    });
  }

  Future<void> _newFolder() async {
    final name = await promptFolderName(context);
    if (name == null || name.isEmpty || !mounted) return;
    createFolder(ref, name);
    setState(() {
      _folder = name;
      _aiHint = null;
    });
  }

  Future<void> _aiSuggest() async {
    if (_aiBusy) return;
    final folders = ref.read(dbProvider).folderNames();
    final s = ref.read(settingsProvider);
    if (!s.aiFolderSuggest) {
      setState(() => _aiHint = 'AI 分类建议已在设置里关闭');
      return;
    }
    final suggester = AiFolderSuggester.fromSettings(s);
    if (!suggester.configured) {
      setState(() => _aiHint = '先去 设置 → AI 供应商 配置接口和模型');
      return;
    }
    setState(() {
      _aiBusy = true;
      _aiHint = null;
    });
    try {
      final db = ref.read(dbProvider);
      final title = _title.text.trim().isEmpty
          ? widget.feed.title
          : _title.text.trim();
      final suggestions = await suggester.suggestFolders(
        title: title,
        siteUrl: widget.feed.siteUrl,
        feedUrl: _url.text.trim().isEmpty ? widget.feed.url : _url.text.trim(),
        articleTitles: [
          for (final a in db.articles(feedId: widget.feed.id, limit: 5))
            a.title,
        ],
        folders: folders,
      );
      if (!mounted) return;
      if (suggestions == null || suggestions.isEmpty) {
        setState(() {
          _aiSuggestedFolder = null;
          _aiNewFolder = null;
          _aiHint = 'AI 没找到合适的分类';
        });
        return;
      }
      setState(() {
        _aiSuggestedFolder = suggestions.select;
        _aiNewFolder = suggestions.newFolder;
        _aiHint = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _aiHint = '建议失败：$e');
    } finally {
      if (mounted) setState(() => _aiBusy = false);
    }
  }

  void _save() {
    final route = _rsshubRoute;
    var url = _url.text;
    String? base;
    if (route != null) {
      // 路由不动，地址跟着选中的实例走
      final config = ref.read(rssHubConfigProvider);
      base = _options.rsshubBase ?? config.active ?? widget.feed.rsshubBase!;
      url = RssHub.join(base, route);
    }
    final err = ref
        .read(dbProvider)
        .updateFeed(
          widget.feed.id,
          url: url,
          rsshubBase: route == null ? null : base,
          title: _title.text,
          folder: _folder,
          proxyMode: _options.proxyMode,
          fetchPolicy: _options.fetchPolicy,
          refreshInterval: _options.refreshInterval,
          translateLang: _options.translateLang,
          translateMode: _options.translateMode,
        );
    if (err != null) {
      setState(() => _error = err);
      return;
    }
    // 抓取策略改了：已缓存的正文作废，下次打开按新策略重抓
    if (_options.fetchPolicy != widget.feed.fetchPolicy) {
      ref.read(dbProvider).clearFeedContent(widget.feed.id);
    }
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final folders = ref.read(dbProvider).folderNames();

    return FDialog(
      animation: widget.animation,
      style: const FDialogStyleDelta.delta(
        insetPadding: EdgeInsetsGeometryDelta.value(
          EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        ),
      ),
      constraints: BoxConstraints(
        minWidth: 280,
        maxWidth: 460,
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      builder: (context, style) {
        // 文件夹选择等未迁完的内部控件仍是 Material，给它们留一层透明 Material
        final content = Material(
          type: MaterialType.transparency,
          textStyle: DefaultTextStyle.of(context).style,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 标题钉在顶部，不跟着内容滚走
              Padding(
                padding: const EdgeInsets.fromLTRB(22, 20, 22, 0),
                child: Text('编辑订阅', style: style.titleTextStyle),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(22, 16, 22, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '名称',
                        style: TextStyle(fontSize: 12, color: p.muted),
                      ),
                      const SizedBox(height: 6),
                      FTextField(
                        control: FTextFieldControl.managed(controller: _title),
                        size: FTextFieldSizeVariant.sm,
                      ),
                      const SizedBox(height: 14),
                      if (_rsshubRoute case final route?) ...[
                        RssHubRoutePanel(
                          route: route,
                          base: _options.rsshubBase ?? widget.feed.rsshubBase,
                          instances: <String>{
                            if (widget.feed.rsshubBase != null)
                              widget.feed.rsshubBase!,
                            if (_options.rsshubBase != null)
                              _options.rsshubBase!,
                            ...ref.read(rssHubConfigProvider).instances,
                          }.toList(),
                          onBaseChanged: (v) => setState(
                            () => _options = _options.copyWith(rsshubBase: v),
                          ),
                        ),
                      ] else ...[
                        Text(
                          '订阅地址',
                          style: TextStyle(fontSize: 12, color: p.muted),
                        ),
                        const SizedBox(height: 6),
                        FTextField(
                          control: FTextFieldControl.managed(controller: _url),
                          size: FTextFieldSizeVariant.sm,
                          onSubmit: (_) => _save(),
                        ),
                      ],
                      const SizedBox(height: 14),
                      FolderPicker(
                        folders: folders,
                        selected: _folder,
                        onSelected: (v) => setState(() {
                          _folder = v;
                          _aiSuggestedFolder = null;
                          _aiNewFolder = null;
                          _aiHint = null;
                        }),
                        onNewFolder: _newFolder,
                        onAiSuggest: ref.read(settingsProvider).aiFolderSuggest
                            ? _aiSuggest
                            : null,
                        aiBusy: _aiBusy,
                        aiHint: _aiHint,
                        aiSuggestedFolder: _aiSuggestedFolder,
                        onAcceptAiSuggestedFolder: _acceptAiSuggestedFolder,
                        aiNewFolder: _aiNewFolder,
                        onAcceptAiNewFolder: _acceptAiNewFolder,
                      ),
                      const SizedBox(height: 8),
                      FeedOptionsEditor(
                        value: _options,
                        onChanged: (v) => setState(() => _options = v),
                        initiallyExpanded: !_options.isDefault,
                      ),
                      if (_error != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          _error!,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.5,
                            color: p.accent,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    FButton(
                      variant: FButtonVariant.ghost,
                      size: FButtonSizeVariant.sm,
                      mainAxisSize: MainAxisSize.min,
                      onPress: () => Navigator.pop(context),
                      child: const Text('取消'),
                    ),
                    const SizedBox(width: 6),
                    FButton(
                      size: FButtonSizeVariant.sm,
                      mainAxisSize: MainAxisSize.min,
                      onPress: _save,
                      child: const Text('保存'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
        final animation = widget.animation;
        if (animation == null) return content;
        return AnimatedBuilder(
          animation: animation,
          child: content,
          builder: (context, child) => Transform.translate(
            // Magpie 弹窗：从下方 24px 处按阻尼弹簧升到位
            offset: Offset(
              0,
              24 * (1 - Motion.spring.transform(animation.value)),
            ),
            child: child,
          ),
        );
      },
    );
  }
}
