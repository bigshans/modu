import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui/forui.dart';

import '../data/feed_service.dart';
import '../data/models.dart';
import '../services/ai_summary.dart';
import '../services/rsshub.dart';
import '../services/rsshub_rules.dart';
import '../state/providers.dart';
import 'feed_options_editor.dart';
import 'folder_actions.dart';
import 'folder_picker.dart';
import 'rsshub_route_panel.dart';
import 'rsshub_route_picker.dart';
import 'format.dart';
import 'motion.dart';
import 'notice.dart';
import '../theme.dart';

Future<void> showAddFeedDialog(
  BuildContext context,
  WidgetRef ref, {
  String? folder,
}) async {
  await showFDialog<void>(
    context: context,
    useSafeArea: true,
    builder: (context, style, animation) =>
        _AddFeedDialog(initialFolder: folder, animation: animation),
  );
}

class _AddFeedDialog extends ConsumerStatefulWidget {
  const _AddFeedDialog({this.initialFolder, this.animation});

  /// 从某个文件夹的菜单进来时，新订阅默认放进这个文件夹
  final String? initialFolder;

  /// Forui 弹窗的入场/退场动画，由 [showFDialog] 传入。
  final Animation<double>? animation;

  @override
  ConsumerState<_AddFeedDialog> createState() => _AddFeedDialogState();
}

class _AddFeedDialogState extends ConsumerState<_AddFeedDialog> {
  final _ctrl = TextEditingController();
  final _focus = FocusNode();
  bool _busy = false;
  String? _error;
  String? _folder;

  /// 和编辑订阅同一套可选项（更新频率 / 翻译 / 抓取 / 代理 / RSSHub 实例）
  FeedOptions _options = const FeedOptions();

  /// AI 分类建议（只选中文件夹，不自动提交）
  bool _aiBusy = false;
  String? _aiHint;
  String? _aiSuggestedFolder;
  String? _aiNewFolder;

  /// 「查找订阅源」的结果
  bool _probing = false;
  String _lastText = '';
  List<FeedCandidate>? _candidates;
  String? _probeError;

  @override
  void initState() {
    super.initState();
    _folder = widget.initialFolder;
    // 剪贴板里如果是个链接，直接预填
    Clipboard.getData(Clipboard.kTextPlain).then((d) {
      final t = d?.text?.trim();
      if (t != null &&
          (t.startsWith('http') || t.startsWith('feed://')) &&
          _ctrl.text.isEmpty) {
        setState(() => _ctrl.text = t);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _focus.requestFocus());
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _submit([String? preset]) async {
    final url = preset ?? _ctrl.text;
    if (url.trim().isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final freshIds = <int>[];
      final instances = ref.read(rssHubConfigProvider).instances;
      final hub = RssHub.parse(url, instances);
      final active =
          ref.read(rssHubConfigProvider).active ??
          (instances.isEmpty ? null : instances.first);
      final options = hub == null
          ? _options.copyWith(rsshubBase: null)
          : _options.copyWith(
              rsshubBase: _options.rsshubBase ?? hub.base ?? active,
            );
      final feed = await ref
          .read(feedServiceProvider)
          .add(
            url,
            folder: _folder,
            onInserted: freshIds.add,
            options: options,
          );
      ref.read(feedsProvider.notifier).reload();
      ref.read(articlesProvider.notifier).reload();
      // RSSHub 路由添加时不发请求：订阅先落地，内容在这里后台补
      if (feed.rsshubBase != null) {
        unawaited(ref.read(syncProvider.notifier).fillOne(feed));
      }
      // 新订阅里已经进来的文章，同样把列表译文补上
      if (freshIds.isNotEmpty) {
        unawaited(
          ref.read(listTranslatorProvider.notifier).translate(freshIds),
        );
      }
      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      Navigator.pop(context);
      // 订阅已经建好了，只是这次没拉到内容（503 / 实例挂了）：说清楚，别让人以为失败
      final err = feed.lastError;
      if (err != null) {
        showNoticeFrom(
          messenger,
          '已订阅《${feed.title}》，但这次没拉通：$err',
          duration: const Duration(seconds: 5),
        );
      } else if (feed.rsshubBase != null) {
        showNoticeFrom(messenger, '已订阅《${feed.title}》，内容在后台拉取');
      } else {
        showNoticeFrom(messenger, '已订阅《${feed.title}》');
      }
    } catch (e, st) {
      debugPrint('ADD_FEED_FAILED: $e\n$st');
      if (!mounted) return;
      final message = e.toString().replaceFirst('FeedFormatException: ', '');
      // 粘的是站点首页：别让人再去找按钮，直接自动探测这个站点的订阅源
      if (preset == null && message.contains('返回的是网页')) {
        setState(() {
          _busy = false;
          _error = null;
        });
        await _findFeeds();
        return;
      }
      setState(() {
        _busy = false;
        _error = message;
      });
    }
  }

  /// 打开站点的订阅源列表
  Future<void> _findFeeds() async {
    final url = _ctrl.text.trim();
    if (url.isEmpty || _busy || _probing) return;
    setState(() {
      _probing = true;
      _error = null;
      _probeError = null;
      _candidates = null;
    });
    try {
      final list = await ref.read(feedServiceProvider).findFeeds(url);
      if (!mounted) return;
      setState(() {
        _probing = false;
        _candidates = list;
        if (list.isNotEmpty) {
          _probeError = null;
        } else {
          // 没结果也把「为什么没有 RSSHub 建议」说清楚
          _probeError = RssHubRules.cachedCount(ref.read(dbProvider)) == 0
              ? '这个站点没找到订阅源；RSSHub 站点规则也没下载成功，可以去 设置 → RSSHub 手动下载'
              : '这个站点没找到能用的订阅源';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _probing = false;
        _probeError = e.toString().replaceFirst('FeedFormatException: ', '');
      });
    }
  }

  Future<void> _newFolder() async {
    if (_busy) return;
    final name = await promptFolderName(context);
    if (name == null || name.isEmpty || !mounted) return;
    createFolder(ref, name);
    setState(() {
      _folder = name;
      _aiHint = null;
    });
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

  /// 点按钮才请求：先看订阅信息，再让 AI 从已有文件夹里建议一个
  Future<void> _aiSuggest() async {
    if (_aiBusy || _busy) return;
    final raw = _ctrl.text.trim();
    if (raw.isEmpty) {
      setState(() => _aiHint = '先填订阅地址，再点 AI 建议');
      return;
    }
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
      final info = await ref.read(feedServiceProvider).previewFeed(raw);
      final suggestions = await suggester.suggestFolders(
        title: info.title,
        siteUrl: info.siteUrl,
        feedUrl: info.url,
        articleTitles: info.articleTitles,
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
      setState(() {
        _aiHint =
            '建议失败：${e.toString().replaceFirst('FeedFormatException: ', '')}';
      });
    } finally {
      if (mounted) setState(() => _aiBusy = false);
    }
  }

  /// 不知道路由是什么：从站点规则里搜一条，填好参数再塞回输入框
  Future<void> _pickRoute() async {
    if (_busy) return;
    final route = await showRssHubRoutePicker(context);
    if (!mounted || route == null) return;
    final clean = route.startsWith('/') ? route.substring(1) : route;
    setState(() {
      _ctrl.text = 'rsshub://$clean';
      _error = null;
      _probeError = null;
      _candidates = null;
    });
  }

  /// 「查找订阅源」转圈时到底在干嘛——首次要下 RSSHub 规则，得说清楚
  String _probingNote() {
    if (RssHub.parse(_ctrl.text, ref.read(rssHubConfigProvider).instances) !=
        null) {
      return '正在这个实例上试这条路由…';
    }
    if (RssHubRules.cachedCount(ref.read(dbProvider)) > 0) {
      return '正在这个站点里找订阅源…';
    }
    return '正在这个站点里找订阅源（第一次还会下载 RSSHub 站点规则，约 1MB）…';
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final instances = ref.read(rssHubConfigProvider).instances;
    final hub = RssHub.parse(_ctrl.text, instances);
    final active =
        ref.read(rssHubConfigProvider).active ??
        (instances.isEmpty ? null : instances.first);
    final selectedBase = hub == null
        ? null
        : _options.rsshubBase ?? hub.base ?? active;
    return FDialog(
      animation: widget.animation,
      style: const FDialogStyleDelta.delta(
        insetPadding: EdgeInsetsGeometryDelta.value(
          EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        ),
      ),
      // 文件夹多 / 小窗口时内容会顶破弹窗，所以内容区独立滚动、按钮钉在底部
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
                child: Text('添加订阅', style: style.titleTextStyle),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(22, 10, 22, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '粘贴 RSS/Atom 地址或 RSSHub 路由：rsshub://twitter/user/xxx、/twitter/user/xxx，'
                        '或者某个实例下的完整地址。\n'
                        '粘站点首页也行：添加时会自动帮你找这个站点的订阅源（也可以点「查找订阅源」手动探测）。',
                        style: style.bodyTextStyle.copyWith(
                          fontSize: 12,
                          height: 1.6,
                        ),
                      ),
                      const SizedBox(height: 16),
                      FTextField(
                        control: FTextFieldControl.managed(
                          controller: _ctrl,
                          onChange: (v) {
                            // 光标/选区变化也会回调，只有文本真变了才重建
                            if (v.text == _lastText) return;
                            _lastText = v.text;
                            setState(() {});
                          },
                        ),
                        focusNode: _focus,
                        enabled: !_busy,
                        onSubmit: (_) => _submit(),
                        hint: 'https://example.com/feed.xml 或 rsshub://twitter/user/xxx',
                        size: FTextFieldSizeVariant.sm,
                      ),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: FButton(
                          onPress: _busy ? null : _pickRoute,
                          variant: FButtonVariant.ghost,
                          size: FButtonSizeVariant.xs,
                          mainAxisSize: MainAxisSize.min,
                          prefix: Icon(
                            FLucideIcons.route,
                            size: 15,
                            color: p.muted,
                          ),
                          child: const Text(
                            '不知道路由？找一条并填参数',
                            style: TextStyle(fontSize: 12),
                          ),
                        ),
                      ),
                      if (hub != null) ...[
                        const SizedBox(height: 2),
                        RssHubRoutePanel(
                          route: hub.route,
                          base: selectedBase,
                          instances: <String>{
                            ?selectedBase,
                            ?hub.base,
                            ?active,
                            ...instances,
                          }.toList(),
                          onBaseChanged: (v) => setState(
                            () => _options = _options.copyWith(rsshubBase: v),
                          ),
                          enabled: !_busy,
                        ),
                      ],
                      const SizedBox(height: 10),
                      FolderPicker(
                        folders: ref.read(dbProvider).folderNames(),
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
                        enabled: !_busy,
                      ),
                      const SizedBox(height: 4),
                      FeedOptionsEditor(
                        value: _options,
                        onChanged: (v) => setState(() => _options = v),
                        enabled: !_busy,
                      ),
                      if (_error != null) ...[
                        const SizedBox(height: 10),
                        Text(
                          _error!,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.5,
                            color: p.accent,
                          ),
                        ),
                      ],
                      if (_probing) ...[
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.8,
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                _probingNote(),
                                style: TextStyle(fontSize: 12, color: p.muted),
                              ),
                            ),
                          ],
                        ),
                      ],
                      if (_probeError != null) ...[
                        const SizedBox(height: 10),
                        Text(
                          _probeError!,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.5,
                            color: p.accent,
                          ),
                        ),
                      ],
                      if (_candidates case final list?
                          when list.isNotEmpty) ...[
                        const SizedBox(height: 14),
                        Text(
                          list.every((c) => c.viaRssHub)
                              ? 'RSSHub 能为这个站点生成 ${list.length} 个订阅，点一个即可添加'
                              : list.any((c) => c.viaRssHub)
                              ? '找到 ${list.length} 个订阅源（带 RSSHub 的是按站点规则生成的），点一个即可订阅'
                              : '找到 ${list.length} 个可用的订阅源，点一个即可订阅',
                          style: TextStyle(fontSize: 12, color: p.muted),
                        ),
                        const SizedBox(height: 6),
                        for (final c in list)
                          _CandidateRow(
                            candidate: c,
                            onTap: () => _submit(c.url),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
                // OverflowBar：一行放得下就靠右排，手机 / 大字号下放不下就堆成两行，不会溢出
                child: OverflowBar(
                  alignment: MainAxisAlignment.end,
                  overflowAlignment: OverflowBarAlignment.end,
                  spacing: 6,
                  overflowSpacing: 6,
                  children: [
                    FButton(
                      variant: FButtonVariant.ghost,
                      size: FButtonSizeVariant.sm,
                      mainAxisSize: MainAxisSize.min,
                      onPress: (_busy || _probing) ? null : _findFeeds,
                      child: const Text(
                        '查找订阅源',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                    FButton(
                      variant: FButtonVariant.ghost,
                      size: FButtonSizeVariant.sm,
                      mainAxisSize: MainAxisSize.min,
                      onPress: _busy ? null : () => Navigator.pop(context),
                      child: const Text('取消'),
                    ),
                    FButton(
                      size: FButtonSizeVariant.sm,
                      mainAxisSize: MainAxisSize.min,
                      onPress: _busy ? null : () => _submit(),
                      child: _busy
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('添加'),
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

/// 「查找订阅源」列表里的一行
class _CandidateRow extends StatelessWidget {
  const _CandidateRow({required this.candidate, required this.onTap});

  final FeedCandidate candidate;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final latest = candidate.latest;
    final label = candidate.label?.trim();
    final source = candidate.viaRssHub
        ? 'RSSHub'
        : (candidate.sourceLabel ?? '').trim();
    final meta = <String>[
      if (label != null && label.isNotEmpty && label != candidate.title) label,
      if (source.isNotEmpty) source,
      if (candidate.itemCount > 0) '${candidate.itemCount} 条',
      if (latest != null) relativeTime(latest),
    ];
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      highlightColor: p.accent.withValues(alpha: 0.07),
      splashColor: p.accent.withValues(alpha: 0.06),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(
                candidate.viaRssHub ? FLucideIcons.route : FLucideIcons.rss,
                size: 15,
                color: p.accent,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    candidate.title.isEmpty ? candidate.url : candidate.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: p.text),
                  ),
                  if (meta.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      meta.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: p.accent),
                    ),
                  ],
                  const SizedBox(height: 2),
                  Text(
                    candidate.url,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.35,
                      color: p.muted,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(FLucideIcons.circlePlus, size: 17, color: p.muted),
            ),
          ],
        ),
      ),
    );
  }
}
