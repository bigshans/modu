import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../theme.dart';
import 'motion.dart';

/// 单个订阅的可选项（更新频率 / 翻译 / 正文抓取 / 代理 / RSSHub 实例）。
///
/// 新增订阅和编辑订阅共用这一个组件：默认收起，只露出一行摘要，点开才展开
/// 几组紧凑的色块选项——两边的可配置项完全对等，又不会一屏糊满控件。
class FeedOptionsEditor extends StatefulWidget {
  const FeedOptionsEditor({
    super.key,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    this.initiallyExpanded = false,
  });

  final FeedOptions value;
  final ValueChanged<FeedOptions> onChanged;
  final bool enabled;

  /// 已经自定义过设置的订阅默认展开，一眼能看到改过什么
  final bool initiallyExpanded;

  @override
  State<FeedOptionsEditor> createState() => _FeedOptionsEditorState();
}

class _FeedOptionsEditorState extends State<FeedOptionsEditor> {
  late bool _expanded = widget.initiallyExpanded;

  String get _summary {
    final v = widget.value;
    final parts = <String>[
      switch (v.refreshInterval) {
        null => '',
        0 => '只手动更新',
        final m when m % 60 == 0 => '每 ${m ~/ 60} 小时更新',
        final m => '每 $m 分钟更新',
      },
      switch (v.translateMode) {
        'bilingual' => '双语对照',
        'translated' => '仅译文',
        'off' => '不自动翻译',
        _ => '',
      },
      _langLabel(v.translateLang) ?? '',
      switch (v.fetchPolicy) {
        'always' => '总是抓网页',
        'never' => '只用订阅内容',
        _ => '',
      },
      switch (v.proxyMode) {
        'proxy' => '走代理',
        'direct' => '直连',
        _ => '',
      },
    ].where((s) => s.isNotEmpty).toList(growable: false);
    if (parts.isEmpty) return '全部跟随全局';
    return parts.join(' · ');
  }

  static String? _langLabel(String? code) => switch (code) {
    null => null,
    'zh-CN' => '简体中文',
    'zh-TW' => '繁體中文',
    'en' => 'English',
    'ja' => '日本語',
    _ => code,
  };

  static const _intervals = <int, String>{
    15: '15 分钟',
    30: '30 分钟',
    60: '1 小时',
    180: '3 小时',
    360: '6 小时',
    0: '只手动',
  };

  static const _translateModes = <String, String>{
    'auto': '跟随全局',
    'bilingual': '双语对照',
    'translated': '仅译文',
    'off': '不自动翻译',
  };

  static const _translateLangs = <String?, String>{
    null: '跟随全局',
    'zh-CN': '简体中文',
    'zh-TW': '繁體中文',
    'en': 'English',
    'ja': '日本語',
  };

  static const _fetchPolicies = <String, String>{
    'auto': '跟随全局',
    'always': '总是抓网页',
    'never': '只用订阅内容',
  };

  static const _proxyModes = <String, String>{
    'auto': '跟随全局',
    'proxy': '走代理',
    'direct': '直连',
  };

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final v = widget.value;

    final intervals = <int?, String>{
      null: '跟随全局',
      ..._intervals,
      if (v.refreshInterval != null && !_intervals.containsKey(v.refreshInterval))
        v.refreshInterval!: '每 ${v.refreshInterval} 分钟',
    };
    final langs = <String?, String>{
      ..._translateLangs,
      if (!_translateLangs.containsKey(v.translateLang))
        v.translateLang: v.translateLang!,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: widget.enabled ? () => setState(() => _expanded = !_expanded) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
            child: Row(
              children: [
                Icon(Icons.tune_rounded, size: 15, color: p.muted),
                const SizedBox(width: 6),
                Text(
                  '更多设置',
                  style: TextStyle(fontSize: 12, color: p.text),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _summary,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: p.muted),
                  ),
                ),
                AnimatedRotation(
                  turns: _expanded ? 0.5 : 0,
                  duration: Motion.row,
                  curve: Motion.ease,
                  child: Icon(Icons.expand_more_rounded, size: 16, color: p.muted),
                ),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: Motion.row,
          curve: Motion.ease,
          alignment: Alignment.topCenter,
          child: _expanded
              ? Container(
                  margin: const EdgeInsets.only(top: 2, bottom: 4),
                  padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
                  decoration: BoxDecoration(
                    color: p.surfaceAlt.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: p.border.withValues(alpha: 0.8)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _chipGroup<int?>(
                        p,
                        label: '更新频率',
                        value: v.refreshInterval,
                        values: intervals,
                        onChanged: (x) =>
                            widget.onChanged(v.copyWith(refreshInterval: x)),
                      ),
                      _chipGroup<String>(
                        p,
                        label: '翻译方式',
                        value: v.translateMode,
                        values: _translateModes,
                        onChanged: (x) =>
                            widget.onChanged(v.copyWith(translateMode: x)),
                      ),
                      _chipGroup<String?>(
                        p,
                        label: '目标语言',
                        value: v.translateLang,
                        values: langs,
                        onChanged: (x) =>
                            widget.onChanged(v.copyWith(translateLang: x)),
                      ),
                      _chipGroup<String>(
                        p,
                        label: '正文抓取',
                        value: v.fetchPolicy,
                        values: _fetchPolicies,
                        onChanged: (x) =>
                            widget.onChanged(v.copyWith(fetchPolicy: x)),
                      ),
                      _chipGroup<String>(
                        p,
                        label: '网络代理',
                        value: v.proxyMode,
                        values: _proxyModes,
                        onChanged: (x) => widget.onChanged(v.copyWith(proxyMode: x)),
                      ),
                    ],
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _chipGroup<T>(
    AppPalette p, {
    required String label,
    required T value,
    required Map<T, String> values,
    required ValueChanged<T> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(fontSize: 11.5, color: p.muted),
          ),
          const SizedBox(height: 5),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final e in values.entries)
                _optionChip(
                  p,
                  label: e.value,
                  selected: value == e.key,
                  onTap: widget.enabled ? () => onChanged(e.key) : null,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _optionChip(
    AppPalette p, {
    required String label,
    required bool selected,
    required VoidCallback? onTap,
  }) {
    final chip = Semantics(
      button: true,
      selected: selected,
      enabled: onTap != null,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: AnimatedContainer(
            duration: Motion.hover,
            curve: Motion.colorEase,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: selected ? p.accent.withValues(alpha: 0.12) : p.surface,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: selected ? p.accent.withValues(alpha: 0.5) : p.border,
              ),
            ),
            child: AnimatedDefaultTextStyle(
              duration: Motion.hover,
              curve: Motion.colorEase,
              style: TextStyle(
                fontSize: 11.5,
                color: selected ? p.accent : p.text,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
              child: Text(label),
            ),
          ),
        ),
      ),
    );
    return onTap == null ? chip : PressScale(child: chip);
  }
}
