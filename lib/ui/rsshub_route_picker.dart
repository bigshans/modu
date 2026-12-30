import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/rsshub_rules.dart';
import '../state/providers.dart';
import '../theme.dart';

/// 不知道 RSSHub 路由叫什么时，从站点规则里搜一条、把参数填上。
/// 返回填好的路由（以 / 开头），取消返回 null。
Future<String?> showRssHubRoutePicker(BuildContext context) {
  return showDialog<String>(
    context: context,
    builder: (_) => const _RssHubRoutePickerDialog(),
  );
}

class _RssHubRoutePickerDialog extends ConsumerStatefulWidget {
  const _RssHubRoutePickerDialog();

  @override
  ConsumerState<_RssHubRoutePickerDialog> createState() =>
      _RssHubRoutePickerDialogState();
}

class _RssHubRoutePickerDialogState
    extends ConsumerState<_RssHubRoutePickerDialog> {
  final _search = TextEditingController();
  final _fields = <String, TextEditingController>{};

  bool _loading = true;
  String? _error;
  List<RssHubRouteTemplate> _all = const [];
  List<RssHubRouteTemplate> _results = const [];
  RssHubRouteTemplate? _selected;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final db = ref.read(dbProvider);
    final instances = ref.read(rssHubConfigProvider).instances;
    try {
      final list = await RssHubRules(db, instances: instances).catalog();
      if (!mounted) return;
      setState(() {
        _loading = false;
        _all = list;
        _results = RssHubRules.searchCatalog(list, _query);
        if (list.isEmpty) {
          _error = '没拉到站点规则，可能是网络或实例不通。点重试，或者直接在添加框里粘路由。';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '读取路由规则失败：$e';
      });
    }
  }

  void _select(RssHubRouteTemplate t) {
    final old = _fields.values.toList(growable: false);
    _fields.clear();
    for (final name in t.params.keys) {
      _fields[name] = TextEditingController();
    }
    setState(() => _selected = t);
    if (old.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final c in old) {
        c.dispose();
      }
    });
  }

  void _onQueryChanged(String v) {
    final next = RssHubRules.searchCatalog(_all, v);
    setState(() {
      _query = v;
      _results = next;
    });
  }

  Map<String, String> _values() => {
    for (final e in _fields.entries) e.key: e.value.text,
  };

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final selected = _selected;
    final route = selected?.fill(_values());

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 520,
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 14, 8, 0),
              child: Row(
                children: [
                  if (selected != null)
                    IconButton(
                      tooltip: '返回搜索',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.arrow_back_rounded, size: 19, color: p.muted),
                      onPressed: () => setState(() => _selected = null),
                    )
                  else
                    const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      selected == null ? '找 RSSHub 路由' : '填写路由参数',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: p.text,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.close_rounded, size: 19, color: p.muted),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            Flexible(
              child: _loading
                  ? _loadingView(p)
                  : _error != null
                      ? _errorView(p)
                      : selected == null
                          ? _searchView(p)
                          : _paramView(p, selected, route),
            ),
            if (selected != null && !_loading && _error == null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => setState(() => _selected = null),
                      child: const Text('返回搜索'),
                    ),
                    const SizedBox(width: 6),
                    FilledButton(
                      onPressed: route == null
                          ? null
                          : () => Navigator.pop(context, route),
                      child: const Text('使用这个路由'),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _loadingView(AppPalette p) {
    final db = ref.read(dbProvider);
    final hasCache = RssHubRules.cachedCount(db) > 0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 16, 22, 26),
      child: Row(
        children: [
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              hasCache ? '正在加载路由…' : '正在下载站点规则…',
              style: TextStyle(fontSize: 12, height: 1.6, color: p.muted),
            ),
          ),
        ],
      ),
    );
  }

  Widget _errorView(AppPalette p) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 8, 22, 22),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _error!,
            style: TextStyle(fontSize: 12.5, height: 1.6, color: p.accent),
          ),
          const SizedBox(height: 12),
          TextButton.icon(
            onPressed: _load,
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: const Text('重试'),
          ),
        ],
      ),
    );
  }

  Widget _searchView(AppPalette p) {
    final results = _results;
    // 行高按字号比例给足余量，固定行高后滚动条快速拖动不用反复量高度
    final extent = MediaQuery.textScalerOf(context).scale(76);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 4, 18, 8),
          child: TextField(
            controller: _search,
            autofocus: true,
            style: const TextStyle(fontSize: 13.5),
            onChanged: _onQueryChanged,
            decoration: const InputDecoration(
              hintText: '搜站点 / 关键词 / 路由，例如 bilibili 动态、github issue',
              isDense: true,
              prefixIcon: Icon(Icons.search_rounded, size: 18),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
          child: Text(
            _query.trim().isEmpty
                ? '共 ${_all.length} 条路由，输入站点名或关键词搜索'
                : '匹配 ${results.length} 条',
            style: TextStyle(fontSize: 11, color: p.muted),
          ),
        ),
        Expanded(
          child: results.isEmpty
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 20, 24),
                  child: Text(
                    '没找到匹配的路由，换个关键词试试；也可以在添加框里直接粘 rsshub://… 路由',
                    style: TextStyle(fontSize: 12, height: 1.6, color: p.muted),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                  itemCount: results.length,
                  itemExtent: extent,
                  itemBuilder: (context, i) => _routeItem(p, results[i]),
                ),
        ),
      ],
    );
  }

  Widget _routeItem(AppPalette p, RssHubRouteTemplate t) {
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: p.border.withValues(alpha: 0.5)),
        ),
      ),
      child: _routeRow(p, t),
    );
  }

  Widget _routeRow(AppPalette p, RssHubRouteTemplate t) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => _select(t),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t.label.isEmpty ? t.target : t.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: p.text),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    t.target,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontFamily: 'monospace',
                      color: p.accent,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    t.hostLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: p.muted),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(left: 8, top: 2),
              child: Icon(Icons.chevron_right_rounded, size: 18, color: p.muted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _paramView(AppPalette p, RssHubRouteTemplate t, String? route) {
    final params = t.params;
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 8),
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          decoration: BoxDecoration(
            color: p.surfaceAlt.withValues(alpha: 0.35),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: p.border.withValues(alpha: 0.8)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                t.label.isEmpty ? t.target : t.label,
                style: TextStyle(fontSize: 13, color: p.text),
              ),
              const SizedBox(height: 3),
              Text(
                t.target,
                style: TextStyle(
                  fontSize: 12,
                  fontFamily: 'monospace',
                  color: p.accent,
                ),
              ),
              if (t.description.trim().isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  t.description,
                  style: TextStyle(fontSize: 11, height: 1.5, color: p.muted),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (params.isEmpty)
          Text(
            '这条路由不需要参数，直接用就行。',
            style: TextStyle(fontSize: 12, color: p.muted),
          )
        else ...[
          Text(
            '填写参数（对应路由里的 :xxx）',
            style: TextStyle(fontSize: 12, color: p.muted),
          ),
          const SizedBox(height: 8),
          for (final e in params.entries)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: TextField(
                controller: _fields[e.key],
                style: const TextStyle(fontSize: 13.5),
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: e.key,
                  helperText: e.value ? '可选，留空会省掉这一段' : '必填',
                  isDense: true,
                ),
              ),
            ),
        ],
        const SizedBox(height: 6),
        Text('最终路由', style: TextStyle(fontSize: 12, color: p.muted)),
        const SizedBox(height: 4),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: p.surfaceAlt.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            route ?? '还有必填参数没填',
            style: TextStyle(
              fontSize: 12.5,
              fontFamily: 'monospace',
              color: route == null ? p.accent : p.text,
            ),
          ),
        ),
      ],
    );
  }
}
