import 'package:material_ui/material_ui.dart';

import '../services/lan_payload.dart';
import '../theme.dart';

/// 局域网同步：挑选要采用对方的哪些设置。
///
/// 只返回勾中的 key -> 对方的值；不会动订阅和文章。
class LanSettingsPickPage extends StatefulWidget {
  const LanSettingsPickPage({
    super.key,
    required this.peerSettings,
    required this.localSettings,
    this.title = '同步设置',
    this.note,
  });

  final Map<String, String> peerSettings;
  final Map<String, String> localSettings;
  final String title;
  final String? note;

  @override
  State<LanSettingsPickPage> createState() => _LanSettingsPickPageState();
}

class _LanSettingsPickPageState extends State<LanSettingsPickPage> {
  late final List<String> _keys = _sortedKeys(
    widget.peerSettings.keys.where(isLanSyncSettingKey).toList(growable: false),
  );

  late final Set<String> _picked = {
    for (final k in _keys)
      if ((widget.localSettings[k] ?? '') != (widget.peerSettings[k] ?? '')) k,
  };

  static int _order(String key) {
    const order = [
      'themeMode',
      'accentColor',
      'readerFont',
      'readerFontFamily',
      'readerFontScale',
      'readerWidth',
      'readerWidthAuto',
      'engine',
      'aiProvider',
      'targetLang',
      'bilingual',
      'translateStyle',
      'autoTranslate',
      'autoSummary',
      'aiFolderSuggest',
      'aiDigestAuto',
      'aiDigestBatchSize',
      'aiDigestFocus',
      'aiDigestPrompt',
      'summaryMinChars',
      'adBlock',
      'translatePrompt',
      'summaryPrompt',
      'openaiBase',
      'openaiModel',
      'openaiKey',
      'proxy',
      'fetchPolicy',
      'refreshInterval',
      'notifyUpdates',
      'autoReadOnView',
      'closeToTray',
      'rsshubInstances',
      'rsshubInstancesMine',
      'rsshubInstancesHidden',
      'rsshubInstance',
    ];
    final i = order.indexOf(key);
    if (i >= 0) return i;
    if (key.startsWith('aiKey_')) return 200;
    if (key.startsWith('aiModel_')) return 201;
    if (key.startsWith('aiBase_')) return 202;
    return 300;
  }

  static List<String> _sortedKeys(List<String> keys) {
    final list = [...keys];
    list.sort((a, b) {
      final d = _order(a) - _order(b);
      return d != 0 ? d : a.compareTo(b);
    });
    return list;
  }

  bool _sensitive(String key) =>
      key.toLowerCase().contains('key') || key.toLowerCase().contains('token');

  String _display(String key, String? raw) {
    if (raw == null || raw.isEmpty) return '（默认）';
    if (_sensitive(key)) {
      if (raw.length <= 6) return '••••••';
      return '${raw.substring(0, 4)}…${raw.substring(raw.length - 2)}';
    }
    return switch (key) {
      'themeMode' => switch (raw) {
        'light' => '浅色',
        'dark' => '深色',
        _ => '跟随系统',
      },
      'accentColor' => raw.isEmpty ? '默认' : raw,
      'readerFontScale' => '${((double.tryParse(raw) ?? 1) * 100).round()}%',
      'readerWidth' => '${double.tryParse(raw)?.round() ?? 680}px',
      'readerWidthAuto' => raw == '1' ? '自适应' : '固定宽度',
      'engine' => raw == 'openai' ? 'AI / LLM' : 'Google 翻译',
      'bilingual' ||
      'autoTranslate' ||
      'autoSummary' ||
      'aiFolderSuggest' ||
      'aiDigestAuto' ||
      'adBlock' ||
      'notifyUpdates' ||
      'autoReadOnView' ||
      'closeToTray' => raw == '1' ? '开' : '关',
      'fetchPolicy' => switch (raw) {
        'always' => '总是抓原文',
        'never' => '只看订阅',
        _ => '智能',
      },
      'refreshInterval' => raw == '0' ? '只手动' : '$raw 分钟',
      'translateStyle' => switch (raw) {
        'quote' => '引文',
        'card' => '卡片',
        _ => '普通段落',
      },
      'rsshubInstances' =>
        '${raw.split('\n').where((e) => e.trim().isNotEmpty).length} 个官方实例',
      'rsshubInstancesMine' =>
        '${raw.split('\n').where((e) => e.trim().isNotEmpty).length} 个自己添加的',
      'rsshubInstancesHidden' =>
        '${raw.split('\n').where((e) => e.trim().isNotEmpty).length} 个已移出',
      'openaiKey' || 'proxy' => raw,
      _ => raw,
    };
  }

  String _label(String key) {
    final fixed = switch (key) {
      'themeMode' => '主题',
      'accentColor' => '主题色',
      'readerFont' => '正文字体',
      'readerFontFamily' => '系统字体',
      'readerFontScale' => '正文字号',
      'readerWidth' => '正文宽度',
      'readerWidthAuto' => '正文宽度模式',
      'engine' => '翻译引擎',
      'aiProvider' => 'AI 供应商',
      'targetLang' => '翻译目标语言',
      'bilingual' => '默认显示双语',
      'translateStyle' => '译文样式',
      'autoTranslate' => '自动翻译',
      'autoSummary' => 'AI 摘要',
      'aiFolderSuggest' => 'AI 分类建议',
      'aiDigestAuto' => 'AI 日报自动生成',
      'aiDigestBatchSize' => 'AI 日报每批篇数',
      'aiDigestFocus' => 'AI 日报关注偏好',
      'aiDigestPrompt' => 'AI 日报 Prompt',
      'summaryMinChars' => '摘要最少字数',
      'adBlock' => '内嵌阅读去广告',
      'translatePrompt' => '翻译 Prompt',
      'summaryPrompt' => '摘要 Prompt',
      'openaiBase' => 'AI 接口地址',
      'openaiModel' => 'AI 模型',
      'openaiKey' => 'AI API Key',
      'proxy' => '代理',
      'fetchPolicy' => '正文抓取策略',
      'refreshInterval' => '自动更新间隔',
      'notifyUpdates' => '更新通知',
      'autoReadOnView' => '浏览过就算已读',
      'closeToTray' => '关闭窗口收进托盘',
      'rsshubInstances' => 'RSSHub 官方实例列表',
      'rsshubInstancesMine' => 'RSSHub 自己添加的实例',
      'rsshubInstancesHidden' => 'RSSHub 已移出的官方实例',
      'rsshubInstance' => 'RSSHub 当前实例',
      _ => null,
    };
    if (fixed != null) return fixed;
    if (key.startsWith('aiKey_')) {
      return 'AI Key（${key.substring('aiKey_'.length)}）';
    }
    if (key.startsWith('aiModel_')) {
      return 'AI 模型（${key.substring('aiModel_'.length)}）';
    }
    if (key.startsWith('aiBase_')) {
      return 'AI 接口地址（${key.substring('aiBase_'.length)}）';
    }
    return key;
  }

  void _selectAll(bool on) {
    setState(() {
      _picked.clear();
      if (on) _picked.addAll(_keys);
    });
  }

  void _selectChanged() {
    setState(() {
      _picked
        ..clear()
        ..addAll([
          for (final k in _keys)
            if ((widget.localSettings[k] ?? '') !=
                (widget.peerSettings[k] ?? ''))
              k,
        ]);
    });
  }

  void _confirm() {
    Navigator.pop(context, {
      for (final k in _keys)
        if (_picked.contains(k)) k: widget.peerSettings[k]!,
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final changedCount = _keys
        .where(
          (k) =>
              (widget.localSettings[k] ?? '') != (widget.peerSettings[k] ?? ''),
        )
        .length;
    final canConfirm = _keys.isNotEmpty && _picked.isNotEmpty;

    return Scaffold(
      backgroundColor: p.bg,
      appBar: AppBar(
        backgroundColor: p.bg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: Text(
          widget.title,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          if (widget.note != null) ...[
            Text(widget.note!, style: TextStyle(fontSize: 12, color: p.muted)),
            const SizedBox(height: 4),
          ],
          if (_keys.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
              child: Text(
                '对方没有可同步的设置项。',
                style: TextStyle(fontSize: 12, height: 1.6, color: p.muted),
              ),
            )
          else ...[
            Text(
              '对方带了 ${_keys.length} 项设置，其中 $changedCount 项和本机不同。'
              '只把勾选的项改成对方的，订阅和文章不受影响。',
              style: TextStyle(fontSize: 12, height: 1.6, color: p.muted),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(0, 8, 0, 2),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '要采用对方的设置（已选 ${_picked.length}）',
                      style: TextStyle(
                        fontSize: 11.5,
                        letterSpacing: 0.6,
                        fontWeight: FontWeight.w600,
                        color: p.muted,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _selectChanged,
                    child: const Text('只选变化', style: TextStyle(fontSize: 12)),
                  ),
                  TextButton(
                    onPressed: () => _selectAll(true),
                    child: const Text('全选', style: TextStyle(fontSize: 12)),
                  ),
                  TextButton(
                    onPressed: () => _selectAll(false),
                    child: const Text('全不选', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
            ),
            for (final k in _keys)
              InkWell(
                onTap: () => setState(() {
                  if (!_picked.remove(k)) _picked.add(k);
                }),
                borderRadius: BorderRadius.circular(8),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 2,
                    vertical: 1,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Checkbox(
                        value: _picked.contains(k),
                        onChanged: (v) => setState(() {
                          if (v == true) {
                            _picked.add(k);
                          } else {
                            _picked.remove(k);
                          }
                        }),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      const SizedBox(width: 2),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(top: 2, bottom: 4),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _label(k),
                                style: TextStyle(fontSize: 13, color: p.text),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '本机 ${_display(k, widget.localSettings[k])}'
                                ' → 对方 ${_display(k, widget.peerSettings[k])}',
                                style: TextStyle(
                                  fontSize: 11,
                                  height: 1.4,
                                  color: p.muted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '已选 ${_picked.length} 项',
                  style: TextStyle(fontSize: 12, color: p.muted),
                ),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              const SizedBox(width: 6),
              FilledButton(
                onPressed: canConfirm ? _confirm : null,
                child: const Text('采用选中的'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
