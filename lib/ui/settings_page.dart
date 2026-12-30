import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/db.dart';
import '../services/ai_models.dart';
import '../services/ai_providers.dart';
import '../services/ai_summary.dart';
import '../services/ai_digest.dart';
import '../services/autostart.dart';
import '../services/desktop.dart';
import '../services/feed_icon_cache.dart';
import '../services/system_fonts.dart';
import '../services/web_cache.dart';
import '../services/translation.dart';
import '../services/net.dart';
import '../services/rsshub.dart';
import '../services/rsshub_rules.dart';
import 'format.dart';
import '../state/providers.dart';
import '../theme.dart';
import 'notice.dart';
import 'motion.dart';

void openSettings(BuildContext context) {
  Navigator.of(
    context,
    rootNavigator: true,
  ).push(moduPageRoute(builder: (_) => const SettingsPage()));
}

const _langs = {
  'zh-CN': '简体中文',
  'zh-TW': '繁體中文',
  'en': 'English',
  'ja': '日本語',
  'ko': '한국어',
};

String _engineLabel(String id) => switch (id) {
  'google' => 'Google 翻译',
  'mymemory' => 'MyMemory',
  'libretranslate' => 'LibreTranslate',
  'openai' => 'AI / LLM',
  _ => id,
};

String _rssHubSummary(WidgetRef ref) {
  final cfg = ref.watch(rssHubConfigProvider);
  final active = cfg.active;
  if (active == null || active.isEmpty) return '未配置实例';
  final host = Uri.tryParse(active)?.host;
  final name = (host == null || host.isEmpty) ? active : host;
  return '$name（共 ${cfg.instances.length} 个实例）';
}

void _openSubPage(BuildContext context, Widget page) {
  Navigator.of(context).push(moduPageRoute(builder: (_) => page));
}

PreferredSizeWidget _settingsAppBar(String title, AppPalette p) => AppBar(
  title: Text(
    title,
    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
  ),
  backgroundColor: p.bg,
  surfaceTintColor: Colors.transparent,
  elevation: 0,
);

/// 设置页各子页共用同一套壳：固定标题栏 + 可滚动列表容器
Widget _settingsScaffold(String title, AppPalette p, List<Widget> children) =>
    Scaffold(
      appBar: _settingsAppBar(title, p),
      body: _SettingsBody(children: children),
    );

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  String _query = '';

  final _anchors = <String, GlobalKey>{
    for (final id in const ['外观', '阅读排版', '界面与启动', '功能', '网络', '数据'])
      id: GlobalKey(),
  };

  @override
  void dispose() {
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _clearSearch() {
    _searchCtrl.clear();
    _searchFocus.unfocus();
    setState(() => _query = '');
  }

  void _openHit(_SettingsSearchHit hit) {
    if (hit.page case final build?) {
      _searchFocus.unfocus();
      _openSubPage(context, build());
      return;
    }
    final anchor = hit.anchor;
    _clearSearch();
    if (anchor == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _anchors[anchor]?.currentContext;
      if (ctx == null) return;
      Scrollable.ensureVisible(
        ctx,
        duration: Motion.normal,
        curve: Motion.ease,
        alignment: 0.05,
      );
    });
  }

  Widget _searchField(AppPalette p) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: TextField(
        key: const ValueKey('settings-search-field'),
        controller: _searchCtrl,
        focusNode: _searchFocus,
        onChanged: (v) => setState(() => _query = v),
        style: const TextStyle(fontSize: 13),
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: '搜索设置',
          isDense: true,
          filled: true,
          fillColor: p.surfaceAlt,
          prefixIcon: Icon(Icons.search_rounded, size: 17, color: p.muted),
          prefixIconConstraints: const BoxConstraints(
            minWidth: 34,
            minHeight: 34,
          ),
          suffixIcon: _query.isEmpty
              ? null
              : IconButton(
                  key: const ValueKey('settings-search-clear'),
                  tooltip: '清除搜索',
                  onPressed: _clearSearch,
                  icon: Icon(Icons.close_rounded, size: 16, color: p.muted),
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                ),
          suffixIconConstraints: const BoxConstraints(
            minWidth: 34,
            minHeight: 34,
          ),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 10,
            vertical: 10,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(9),
            borderSide: BorderSide(color: p.border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(9),
            borderSide: BorderSide(color: p.border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(9),
            borderSide: BorderSide(color: p.accent, width: 1.5),
          ),
        ),
      ),
    );
  }

  List<Widget> _searchResults(AppPalette p) {
    final hits = _searchSettings(_query);
    if (hits.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 26, 4, 0),
          child: Center(
            child: Text(
              '没有找到相关设置',
              style: TextStyle(fontSize: 13, color: p.muted),
            ),
          ),
        ),
      ];
    }
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
        child: Text(
          '找到 ${hits.length} 项',
          style: TextStyle(
            fontSize: 11,
            letterSpacing: 0.5,
            fontWeight: FontWeight.w600,
            color: p.muted,
          ),
        ),
      ),
      _Card(
        p,
        children: [
          for (final hit in hits)
            _HoverRow(
              onTap: () => _openHit(hit),
              padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
              child: Row(
                children: [
                  Icon(hit.icon, size: 16, color: p.muted),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          hit.title,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                            color: p.text,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          hit.where,
                          style: TextStyle(fontSize: 11.5, color: p.muted),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: p.muted.withValues(alpha: 0.75),
                  ),
                ],
              ),
            ),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final s = ref.watch(settingsProvider);
    final themeMode = ref.watch(themeModeProvider);
    final searching = _query.trim().isNotEmpty;

    return Scaffold(
      appBar: _settingsAppBar('设置', p),
      body: _SettingsBody(
        children: [
          _searchField(p),
          if (searching) ..._searchResults(p) else ...[
            _Section(p, '外观', key: _anchors['外观']),
            _Card(
              p,
              children: [
                _Radios<ThemeMode>(
                  value: themeMode,
                  options: const {
                    ThemeMode.system: '跟随系统',
                    ThemeMode.light: '浅色',
                    ThemeMode.dark: '深色',
                  },
                  onChanged: (m) =>
                      ref.read(themeModeProvider.notifier).set(m),
                ),
                const _AccentColorRow(),
              ],
            ),
            _Section(p, '阅读排版', key: _anchors['阅读排版']),
            _Card(
              p,
              children: const [
                _FontPicker(),
                _FontSizeRow(),
                _ReaderFontPreview(),
                _ReaderWidthRow(),
              ],
            ),
            _Section(p, '界面与启动', key: _anchors['界面与启动']),
            _Card(
              p,
              children: [
                const _ScalePicker(),
                if (isDesktop)
                  _Switch(
                    title: '关闭窗口时收进托盘',
                    subtitle: '关掉窗口不退出，托盘图标里随时点回来',
                    value: ref.watch(closeToTrayProvider),
                    onChanged: (v) =>
                        ref.read(closeToTrayProvider.notifier).set(v),
                  ),
                if (isDesktop) const _StartupRows(),
              ],
            ),
            _Section(p, '功能', key: _anchors['功能']),
            _Card(
              p,
              children: [
                _SettingsEntry(
                  icon: Icons.menu_book_rounded,
                  title: '阅读',
                  subtitle: '正文抓取 · 浏览过即已读 · 内嵌阅读去广告',
                  onTap: () => _openSubPage(context, const _ReadingPage()),
                ),
                _SettingsEntry(
                  icon: Icons.translate_rounded,
                  title: '翻译与 AI',
                  subtitle:
                      '${_engineLabel(s.engine)} · ${aiProviderById(s.aiProvider)?.name ?? s.aiProvider}${s.openaiModel.trim().isEmpty ? '' : ' · ${s.openaiModel}'}',
                  onTap: () =>
                      _openSubPage(context, const _TranslationAiPage()),
                ),
                _SettingsEntry(
                  icon: Icons.public_rounded,
                  title: '订阅与网络',
                  subtitle: '更新与通知 · ${_rssHubSummary(ref)}',
                  onTap: () =>
                      _openSubPage(context, const _SubscriptionNetworkPage()),
                ),
              ],
            ),
            _Section(p, '网络', key: _anchors['网络']),
            _Card(p, children: [_ProxyField(), _ProxyErrorLine()]),
            _Section(p, '数据', key: _anchors['数据']),
            _Card(
              p,
              children: [
                _SettingsEntry(
                  icon: Icons.storage_rounded,
                  title: '存储',
                  subtitle: '数据库、正文与图片缓存，清理已读内容',
                  onTap: () => _openSubPage(context, const _StoragePage()),
                ),
              ],
            ),
            const SizedBox(height: 30),
          ],
        ],
      ),
    );
  }
}

class _SettingsSearchHit {
  const _SettingsSearchHit(
    this.title,
    this.where,
    this.keywords, {
    this.icon = Icons.settings_outlined,
    this.anchor,
    this.page,
  });

  final String title;
  final String where;
  final String keywords;
  final IconData icon;
  final String? anchor;
  final Widget Function()? page;

  String get haystack => '$title $keywords $where'.toLowerCase();
}

List<_SettingsSearchHit> _searchSettings(String raw) {
  final terms = raw
      .toLowerCase()
      .trim()
      .split(RegExp(r'\s+'))
      .where((t) => t.isNotEmpty)
      .toList(growable: false);
  if (terms.isEmpty) return const [];
  return [
    for (final hit in _settingsSearchIndex)
      if (terms.every(hit.haystack.contains)) hit,
  ];
}

final List<_SettingsSearchHit> _settingsSearchIndex = [
  // 通用
  const _SettingsSearchHit(
    '主题模式',
    '外观',
    '主题 模式 跟随系统 浅色 深色 外观 明暗 theme mode',
    icon: Icons.contrast_rounded,
    anchor: '外观',
  ),
  const _SettingsSearchHit(
    '主题色',
    '外观',
    '主题色 强调色 配色 颜色 色号 accent color',
    icon: Icons.palette_outlined,
    anchor: '外观',
  ),
  const _SettingsSearchHit(
    '正文字体',
    '阅读排版',
    '正文字体 字体 衬线 无衬线 楷体 系统 自定义 font',
    icon: Icons.text_fields_rounded,
    anchor: '阅读排版',
  ),
  const _SettingsSearchHit(
    '正文字号',
    '阅读排版',
    '正文字号 字号 字体大小 缩放 预览 font size',
    icon: Icons.format_size,
    anchor: '阅读排版',
  ),
  const _SettingsSearchHit(
    '正文宽度',
    '阅读排版',
    '正文宽度 宽度 行宽 固定 自适应 width',
    icon: Icons.width_normal,
    anchor: '阅读排版',
  ),
  const _SettingsSearchHit(
    '界面缩放',
    '界面与启动',
    '界面缩放 缩放 界面 大小 高分屏 scale',
    icon: Icons.zoom_in,
    anchor: '界面与启动',
  ),
  const _SettingsSearchHit(
    '关闭窗口时收进托盘',
    '界面与启动',
    '关闭 窗口 托盘 后台 隐藏 tray',
    icon: Icons.minimize,
    anchor: '界面与启动',
  ),
  const _SettingsSearchHit(
    '开机自动启动',
    '界面与启动',
    '开机 自动启动 自启动 启动 登录 autostart',
    icon: Icons.power_settings_new_rounded,
    anchor: '界面与启动',
  ),
  const _SettingsSearchHit(
    '启动时最小化到托盘',
    '界面与启动',
    '启动 最小化 托盘 自启动 tray',
    icon: Icons.minimize,
    anchor: '界面与启动',
  ),
  const _SettingsSearchHit(
    '网络代理',
    '网络',
    '网络代理 代理 服务器 proxy 127.0.0.1 直连 网络',
    icon: Icons.language,
    anchor: '网络',
  ),
  const _SettingsSearchHit(
    '阅读',
    '功能',
    '阅读 正文抓取 已读 内嵌阅读 去广告',
    icon: Icons.menu_book_rounded,
    page: _readingPage,
  ),
  const _SettingsSearchHit(
    '翻译与 AI',
    '功能',
    '翻译 AI 译文 引擎 供应商 摘要 日报 prompt',
    icon: Icons.translate_rounded,
    page: _translationAiPage,
  ),
  const _SettingsSearchHit(
    '订阅与网络',
    '功能',
    '订阅与网络 更新 通知 RSSHub 网络',
    icon: Icons.public_rounded,
    page: _subscriptionNetworkPage,
  ),
  const _SettingsSearchHit(
    '存储',
    '数据',
    '存储 缓存 数据库 图片 图标 网页 清理',
    icon: Icons.storage_rounded,
    page: _storagePage,
  ),
  // 翻译与 AI 子页
  const _SettingsSearchHit(
    '目标语言',
    '翻译与 AI · 翻译',
    '翻译 目标语言 语言 中文 英文 日文',
    icon: Icons.translate_rounded,
    page: _translationAiPage,
  ),
  const _SettingsSearchHit(
    '默认显示双语',
    '翻译与 AI · 翻译',
    '双语 译文 对照 默认显示 翻译',
    icon: Icons.translate_rounded,
    page: _translationAiPage,
  ),
  const _SettingsSearchHit(
    '自动翻译',
    '翻译与 AI · 翻译',
    '自动翻译 翻译 新文章',
    icon: Icons.translate_rounded,
    page: _translationAiPage,
  ),
  const _SettingsSearchHit(
    '译文样式',
    '翻译与 AI · 译文样式',
    '译文样式 引文 卡片 普通段落 样式 翻译',
    icon: Icons.texture,
    page: _translationAiPage,
  ),
  const _SettingsSearchHit(
    '翻译引擎',
    '翻译与 AI · 翻译引擎',
    '翻译引擎 Google MyMemory LibreTranslate AI LLM',
    icon: Icons.translate_rounded,
    page: _translationAiPage,
  ),
  const _SettingsSearchHit(
    '接口地址',
    '翻译与 AI · 翻译引擎',
    '接口地址 地址 libre libretranslate base url',
    icon: Icons.link_rounded,
    page: _translationAiPage,
  ),
  const _SettingsSearchHit(
    'API Key',
    '翻译与 AI · 翻译引擎',
    'API Key 密钥 翻译引擎 libre',
    icon: Icons.vpn_key_outlined,
    page: _translationAiPage,
  ),
  const _SettingsSearchHit(
    'AI 供应商',
    '翻译与 AI · AI 供应商',
    'AI 供应商 provider OpenAI DeepSeek Gemini 模型',
    icon: Icons.auto_awesome,
    page: _translationAiPage,
  ),
  const _SettingsSearchHit(
    '接口地址',
    '翻译与 AI · AI 供应商',
    '接口地址 base url API 供应商',
    icon: Icons.link_rounded,
    page: _translationAiPage,
  ),
  const _SettingsSearchHit(
    'API Key',
    '翻译与 AI · AI 供应商',
    'API Key 密钥 token 供应商',
    icon: Icons.vpn_key_outlined,
    page: _translationAiPage,
  ),
  const _SettingsSearchHit(
    'AI 模型',
    '翻译与 AI · AI 供应商',
    'AI 模型 model 供应商',
    icon: Icons.memory_rounded,
    page: _translationAiPage,
  ),
  const _SettingsSearchHit(
    '自动生成 AI 摘要',
    '翻译与 AI · AI 摘要',
    'AI 摘要 自动 生成 文章摘要',
    icon: Icons.summarize_outlined,
    page: _translationAiPage,
  ),
  const _SettingsSearchHit(
    '最少字数',
    '翻译与 AI · AI 摘要',
    '最少字数 字数 摘要 正文太短',
    icon: Icons.format_size,
    page: _translationAiPage,
  ),
  const _SettingsSearchHit(
    '自动生成 AI 日报',
    '翻译与 AI · AI 日报',
    'AI 日报 自动 生成 日报',
    icon: Icons.newspaper_rounded,
    page: _translationAiPage,
  ),
  const _SettingsSearchHit(
    '每批文章数',
    '翻译与 AI · AI 日报',
    '每批文章数 批 文章数 日报',
    icon: Icons.format_list_numbered,
    page: _translationAiPage,
  ),
  const _SettingsSearchHit(
    '关注偏好',
    '翻译与 AI · AI 日报',
    '关注偏好 偏好 日报 focus',
    icon: Icons.tune_rounded,
    page: _translationAiPage,
  ),
  const _SettingsSearchHit(
    '新订阅让我给分类建议',
    '翻译与 AI · AI 分类建议',
    '分类建议 新订阅 文件夹 分类 AI',
    icon: Icons.category_outlined,
    page: _translationAiPage,
  ),
  const _SettingsSearchHit(
    '翻译 Prompt',
    '翻译与 AI · Prompt',
    '翻译 Prompt 提示词 模板',
    icon: Icons.code_rounded,
    page: _translationAiPage,
  ),
  const _SettingsSearchHit(
    'AI 摘要 Prompt',
    '翻译与 AI · Prompt',
    'AI 摘要 Prompt 提示词 模板',
    icon: Icons.code_rounded,
    page: _translationAiPage,
  ),
  const _SettingsSearchHit(
    'AI 日报 Prompt',
    '翻译与 AI · Prompt',
    'AI 日报 Prompt 提示词 模板',
    icon: Icons.code_rounded,
    page: _translationAiPage,
  ),
  // 阅读子页
  const _SettingsSearchHit(
    '正文抓取',
    '阅读 · 正文抓取',
    '正文抓取 抓取 原网页 全文 智能 fetch',
    icon: Icons.article_outlined,
    page: _readingPage,
  ),
  const _SettingsSearchHit(
    '浏览过就算已读',
    '阅读 · 阅读',
    '浏览过 已读 自动已读 停留 已读',
    icon: Icons.visibility_outlined,
    page: _readingPage,
  ),
  const _SettingsSearchHit(
    '去广告',
    '阅读 · 内嵌阅读',
    '去广告 广告 内嵌阅读 屏蔽 adblock',
    icon: Icons.block,
    page: _readingPage,
  ),
  // 订阅与网络子页
  const _SettingsSearchHit(
    '更新频率',
    '订阅与网络 · 更新',
    '更新频率 更新 间隔 手动 每 15 分钟 每 1 小时',
    icon: Icons.update,
    page: _subscriptionNetworkPage,
  ),
  const _SettingsSearchHit(
    '订阅更新时通知',
    '订阅与网络 · 更新',
    '订阅更新 通知 提醒 后台更新',
    icon: Icons.notifications_none,
    page: _subscriptionNetworkPage,
  ),
  const _SettingsSearchHit(
    'RSSHub 实例',
    '订阅与网络 · RSSHub',
    'RSSHub 实例 地址 路由 规则',
    icon: Icons.rss_feed,
    page: _subscriptionNetworkPage,
  ),
  const _SettingsSearchHit(
    'RSSHub 路由规则',
    '订阅与网络 · RSSHub',
    'RSSHub 路由规则 规则 路由 导入 地址',
    icon: Icons.rule,
    page: _subscriptionNetworkPage,
  ),
  // 存储子页
  const _SettingsSearchHit(
    '缓存占用',
    '存储 · 缓存占用',
    '缓存 占用 数据库 正文缓存 译文缓存 图标缓存 图片缓存 网页缓存 清理',
    icon: Icons.cleaning_services_outlined,
    page: _storagePage,
  ),
  const _SettingsSearchHit(
    '清理已读正文',
    '存储 · 缓存占用',
    '清理 已读 正文 缓存',
    icon: Icons.cleaning_services_outlined,
    page: _storagePage,
  ),
  const _SettingsSearchHit(
    '清理已读译文',
    '存储 · 缓存占用',
    '清理 已读 译文 缓存',
    icon: Icons.cleaning_services_outlined,
    page: _storagePage,
  ),
  const _SettingsSearchHit(
    '清空图片缓存',
    '存储 · 缓存占用',
    '清空 图片 缓存',
    icon: Icons.cleaning_services_outlined,
    page: _storagePage,
  ),
  const _SettingsSearchHit(
    '清空图标缓存',
    '存储 · 缓存占用',
    '清空 图标 缓存',
    icon: Icons.cleaning_services_outlined,
    page: _storagePage,
  ),
  const _SettingsSearchHit(
    '清空网页缓存',
    '存储 · 缓存占用',
    '清空 网页 缓存 WebKit',
    icon: Icons.cleaning_services_outlined,
    page: _storagePage,
  ),
];

Widget _readingPage() => const _ReadingPage();
Widget _translationAiPage() => const _TranslationAiPage();
Widget _subscriptionNetworkPage() => const _SubscriptionNetworkPage();
Widget _storagePage() => const _StoragePage();

class _TranslationAiPage extends ConsumerWidget {
  const _TranslationAiPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = AppColors.of(context);
    final s = ref.watch(settingsProvider);
    return _settingsScaffold('翻译与 AI', p, [
      _Section(p, '翻译'),
      _Card(
        p,
        children: [
          _Radios<String>(
            value: s.targetLang,
            options: _langs,
            onChanged: (v) => ref
                .read(settingsProvider.notifier)
                .update(s.copyWith(targetLang: v)),
          ),
          _Switch(
            title: '默认显示双语',
            subtitle: '译文显示在原文下方，方便对照',
            value: s.bilingual,
            onChanged: (v) => ref
                .read(settingsProvider.notifier)
                .update(s.copyWith(bilingual: v)),
          ),
          _Switch(
            title: '自动翻译',
            subtitle: '新文章标题和摘要先译好，打开正文再跟着翻',
            value: s.autoTranslate,
            onChanged: (v) => ref
                .read(settingsProvider.notifier)
                .update(s.copyWith(autoTranslate: v)),
          ),
        ],
      ),
      _Section(p, '译文样式'),
      _Card(
        p,
        children: [
          _Radios<String>(
            value: s.translationStyle,
            options: const {
              'quote': '引文（左侧竖线 + 淡底）',
              'card': '卡片（淡底圆角）',
              'plain': '普通段落（无装饰）',
            },
            onChanged: (v) => ref
                .read(settingsProvider.notifier)
                .update(s.copyWith(translationStyle: v)),
          ),
        ],
      ),
      _Section(p, '翻译引擎'),
      _Card(
        p,
        children: [
          _Radios<String>(
            value: s.engine,
            options: const {
              'google': 'Google 翻译（免 key）',
              'mymemory': 'MyMemory（免 key，有每日额度）',
              'libretranslate': 'LibreTranslate（公共 / 自建）',
              'openai': 'AI / LLM（使用下面的 AI 供应商）',
            },
            onChanged: (v) => ref
                .read(settingsProvider.notifier)
                .update(s.copyWith(engine: v)),
          ),
          if (s.engine == 'libretranslate') ...[
            _TextField(
              label: '接口地址',
              value: s.libreBase,
              hint: 'https://libretranslate.com 或 http://127.0.0.1:5000',
              onSubmitted: (v) => ref
                  .read(settingsProvider.notifier)
                  .update(s.copyWith(libreBase: v.trim())),
            ),
            _TextField(
              label: 'API Key',
              value: s.libreKey,
              hint: '自建实例可留空；官方实例需 portal 申请的 Key',
              obscure: true,
              onSubmitted: (v) => ref
                  .read(settingsProvider.notifier)
                  .update(s.copyWith(libreKey: v.trim())),
            ),
          ],
        ],
      ),
      _Section(p, 'AI 供应商'),
      _Card(
        p,
        children: [
          _AiProviderChips(
            selected: s.aiProvider,
            onSelected: (id) =>
                ref.read(settingsProvider.notifier).selectAiProvider(id),
          ),
          _TextField(
            label: '接口地址',
            value: s.openaiBase,
            hint: 'https://api.deepseek.com/v1',
            onSubmitted: (v) => ref
                .read(settingsProvider.notifier)
                .update(
                  s.copyWith(openaiBase: v, aiProvider: inferAiProviderId(v)),
                ),
          ),
          _TextField(
            label: 'API Key',
            value: s.openaiKey,
            hint: 'sk-...（本地 Ollama 可留空）',
            obscure: true,
            onSubmitted: (v) => ref
                .read(settingsProvider.notifier)
                .update(s.copyWith(openaiKey: v)),
          ),
          _AiModelRow(
            value: s.openaiModel,
            providerId: s.aiProvider,
            baseUrl: s.openaiBase,
            apiKey: s.openaiKey,
            hint: 'deepseek-chat / qwen2.5:7b',
            onSubmitted: (v) => ref
                .read(settingsProvider.notifier)
                .update(s.copyWith(openaiModel: v)),
          ),
          if (aiProviderById(s.aiProvider) case final preset?)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 2, 12, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      preset.note.isEmpty
                          ? '当前：${preset.name}'
                          : '当前：${preset.name} · ${preset.note}',
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.5,
                        color: p.muted,
                      ),
                    ),
                  ),
                  if (preset.keyUrl != null)
                    TextButton.icon(
                      onPressed: () => launchUrl(
                        Uri.parse(preset.keyUrl!),
                        mode: LaunchMode.externalApplication,
                      ),
                      icon: const Icon(Icons.open_in_new_rounded, size: 14),
                      label: const Text(
                        '获取 API Key',
                        style: TextStyle(fontSize: 12),
                      ),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        foregroundColor: p.accent,
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
      _Section(p, 'AI 摘要'),
      _Card(
        p,
        children: [
          _Switch(
            title: '自动生成 AI 摘要',
            subtitle: '打开文章时自动摘要；正文太短会跳过，不浪费额度',
            value: s.autoSummary,
            onChanged: (v) => ref
                .read(settingsProvider.notifier)
                .update(s.copyWith(autoSummary: v)),
          ),
          _TextField(
            label: '最少字数',
            value: '${s.summaryMinChars}',
            hint: '200（0 = 不限制）',
            onSubmitted: (v) {
              final n = int.tryParse(v.trim());
              final next = n == null ? s.summaryMinChars : n.clamp(0, 99999);
              ref
                  .read(settingsProvider.notifier)
                  .update(s.copyWith(summaryMinChars: next));
            },
          ),
        ],
      ),
      _Section(p, 'AI 日报'),
      _Card(
        p,
        children: [
          _Switch(
            title: '自动生成 AI 日报',
            subtitle: '打开应用后，如果今天有文章且还没生成，就自动生成（会消耗 AI 额度）',
            value: s.aiDigestAuto,
            onChanged: (v) => ref
                .read(settingsProvider.notifier)
                .update(s.copyWith(aiDigestAuto: v)),
          ),
          _TextField(
            label: '每批文章数',
            value: '${s.aiDigestBatchSize}',
            hint: '20（5~50：太小请求多，太大容易超上下文）',
            onSubmitted: (v) {
              final n = int.tryParse(v.trim());
              final next = n == null
                  ? defaultDigestBatchSize
                  : n.clamp(minDigestBatchSize, maxDigestBatchSize);
              ref
                  .read(settingsProvider.notifier)
                  .update(s.copyWith(aiDigestBatchSize: next));
            },
          ),
          _TextField(
            label: '关注偏好',
            value: s.aiDigestFocus,
            hint: '比如：优先 AI、Linux、前端；跳过促销和财经快讯',
            onSubmitted: (v) => ref
                .read(settingsProvider.notifier)
                .update(s.copyWith(aiDigestFocus: v.trim())),
          ),
        ],
      ),
      _Section(p, 'AI 分类建议'),
      _Card(
        p,
        children: [
          _Switch(
            title: '新订阅让我给分类建议',
            subtitle: '添加 / 编辑订阅时显示「AI 建议」，选文件夹或新建都需你确认',
            value: s.aiFolderSuggest,
            onChanged: (v) => ref
                .read(settingsProvider.notifier)
                .update(s.copyWith(aiFolderSuggest: v)),
          ),
        ],
      ),
      _Section(p, 'Prompt'),
      _Card(
        p,
        children: [
          _PromptField(
            title: '翻译 Prompt',
            helper: '支持 {lang} / {target}；翻译引擎选 Google 时无效',
            value: s.translatePrompt.isEmpty
                ? defaultTranslatePrompt
                : s.translatePrompt,
            defaultValue: defaultTranslatePrompt,
            onSubmitted: (v) => ref
                .read(settingsProvider.notifier)
                .update(
                  s.copyWith(
                    translatePrompt: v.trim() == defaultTranslatePrompt
                        ? ''
                        : v,
                  ),
                ),
          ),
          _PromptField(
            title: 'AI 摘要 Prompt',
            helper: '支持 {lang} / {target} / {title} 占位符',
            value: s.summaryPrompt.isEmpty
                ? defaultSummaryPrompt
                : s.summaryPrompt,
            defaultValue: defaultSummaryPrompt,
            onSubmitted: (v) => ref
                .read(settingsProvider.notifier)
                .update(
                  s.copyWith(
                    summaryPrompt: v.trim() == defaultSummaryPrompt ? '' : v,
                  ),
                ),
          ),
          _PromptField(
            title: 'AI 日报 Prompt',
            helper: '支持 {date} / {count} / {focus} 占位符',
            value: s.aiDigestPrompt.isEmpty
                ? defaultDigestPrompt
                : s.aiDigestPrompt,
            defaultValue: defaultDigestPrompt,
            onSubmitted: (v) => ref
                .read(settingsProvider.notifier)
                .update(
                  s.copyWith(
                    aiDigestPrompt: v.trim() == defaultDigestPrompt ? '' : v,
                  ),
                ),
          ),
        ],
      ),
      const SizedBox(height: 30),
    ]);
  }
}

class _ReadingPage extends ConsumerWidget {
  const _ReadingPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = AppColors.of(context);
    final s = ref.watch(settingsProvider);
    return _settingsScaffold('阅读', p, [
      _Section(p, '正文抓取'),
      _Card(
        p,
        children: [
          _Radios<FetchPolicy>(
            value: ref.watch(fetchPolicyProvider),
            options: const {
              FetchPolicy.auto: '智能：订阅里有全文就用，不重复抓网页',
              FetchPolicy.always: '总是抓原网页（最干净，但慢）',
              FetchPolicy.never: '从不抓取，只看订阅给的内容',
            },
            onChanged: (v) => ref.read(fetchPolicyProvider.notifier).set(v),
          ),
        ],
      ),
      _Section(p, '阅读'),
      _Card(
        p,
        children: [
          _Switch(
            title: '浏览过就算已读',
            subtitle: '滚进视野停留一会儿，或鼠标停在上面，就标成已读（Folo 式）',
            value: ref.watch(autoReadOnViewProvider),
            onChanged: (v) => ref.read(autoReadOnViewProvider.notifier).set(v),
          ),
        ],
      ),
      _Section(p, '内嵌阅读'),
      _Card(
        p,
        children: [
          _Switch(
            title: '去广告',
            subtitle: '隐藏广告位，屏蔽常见广告 iframe 和脚本',
            value: s.adBlock,
            onChanged: (v) => ref
                .read(settingsProvider.notifier)
                .update(s.copyWith(adBlock: v)),
          ),
        ],
      ),
      const SizedBox(height: 30),
    ]);
  }
}

class _SubscriptionNetworkPage extends ConsumerWidget {
  const _SubscriptionNetworkPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = AppColors.of(context);
    return _settingsScaffold('订阅与网络', p, [
      _Section(p, '更新'),
      _Card(
        p,
        children: [
          _Radios<int>(
            value: ref.watch(refreshIntervalProvider),
            options: const {
              0: '只手动更新',
              15: '每 15 分钟',
              30: '每 30 分钟',
              60: '每 1 小时',
              180: '每 3 小时',
              360: '每 6 小时',
            },
            onChanged: (v) => ref.read(refreshIntervalProvider.notifier).set(v),
          ),
          if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 2, 12, 12),
              child: Text(
                '前台按这个间隔收取；退到后台交给系统调度，划掉之后不会再自动更新，下次打开会补上。',
                style: TextStyle(fontSize: 11.5, height: 1.6, color: p.muted),
              ),
            ),
          _Switch(
            title: '订阅更新时通知',
            subtitle: '只在后台自动更新发现新文章时提醒；手动刷新不打扰',
            value: ref.watch(notifyUpdatesProvider),
            onChanged: (v) => ref.read(notifyUpdatesProvider.notifier).set(v),
          ),
        ],
      ),
      _Section(p, 'RSSHub'),
      _Card(p, children: const [_RssHubField(), _RssHubRulesRow()]),
      const SizedBox(height: 30),
    ]);
  }
}

class _StoragePage extends ConsumerWidget {
  const _StoragePage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = AppColors.of(context);
    return _settingsScaffold('存储', p, [
      _Section(p, '缓存占用'),
      _Card(p, children: const [_StorageSection()]),
      const SizedBox(height: 30),
    ]);
  }
}

/// 缓存占用与清理
class _StorageSection extends ConsumerStatefulWidget {
  const _StorageSection();

  @override
  ConsumerState<_StorageSection> createState() => _StorageSectionState();
}

class _StorageSectionState extends ConsumerState<_StorageSection> {
  CacheUsage? _usage;
  bool _imageBytes = false;
  int _iconBytes = 0;
  int _webBytes = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _reload());
  }

  void _reload() {
    if (!mounted) return;
    final usage = ref.read(dbProvider).cacheUsage();
    final image = PaintingBinding.instance.imageCache.currentSizeBytes;
    setState(() {
      _usage = usage;
      _imageBytes = image > 0;
    });
    // 图标是落盘缓存，大小要问一下目录
    unawaited(
      FeedIconCache.diskUsage().then((bytes) {
        if (mounted) setState(() => _iconBytes = bytes);
      }),
    );
    // 内嵌浏览（WebKit）的缓存和网站数据也在磁盘上
    if (WebCache.supported) {
      unawaited(
        WebCache.diskUsage().then((bytes) {
          if (mounted) setState(() => _webBytes = bytes);
        }),
      );
    }
  }

  String _fmt(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }

  Future<void> _clear({
    required String what,
    required int Function() run,
  }) async {
    final n = run();
    // 清完让列表重新查一次，已经清掉的译文/正文不会还挂在界面上
    ref.invalidate(articlesProvider);
    _reload();
    if (!mounted) return;
    showNotice(
      context,
      n > 0 ? '$what：清理了 $n 篇' : '$what：没有可清理的内容',
      duration: const Duration(seconds: 2),
    );
  }

  void _clearImages() {
    final cache = PaintingBinding.instance.imageCache;
    cache.clear();
    cache.clearLiveImages();
    setState(() => _imageBytes = false);
    showNotice(context, '图片缓存已清空', duration: const Duration(seconds: 2));
  }

  Future<void> _clearIcons() async {
    await FeedIconCache.clear();
    // 解码结果还在内存里，一并放掉，下次进列表会重新抓
    final cache = PaintingBinding.instance.imageCache;
    cache.clear();
    cache.clearLiveImages();
    _reload();
    if (!mounted) return;
    showNotice(
      context,
      '图标缓存已清空，下次进列表会重新获取',
      duration: const Duration(seconds: 2),
    );
  }

  Future<void> _clearWebCache() async {
    final ok = await WebCache.clear();
    // WebKit 的清理在子进程里异步落盘，稍等再统计，免得刚清完还显示旧大小
    var bytes = ok ? await WebCache.diskUsage() : _webBytes;
    if (ok && bytes > 0) {
      for (var i = 0; i < 8; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        bytes = await WebCache.diskUsage();
        if (bytes == 0) break;
      }
    }
    if (!mounted) return;
    setState(() => _webBytes = bytes);
    showNotice(
      context,
      ok ? '网页缓存已清空' : '网页缓存清理失败',
      error: !ok,
      duration: const Duration(seconds: 2),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final usage = _usage;
    final imageBytes = PaintingBinding.instance.imageCache.currentSizeBytes;

    final rows = <Widget>[
      if (usage != null) ...[
        _StorageRow(
          label: '数据库',
          value: '${_fmt(usage.database)}  ·  ${usage.articles} 篇文章',
        ),
        _StorageRow(
          label: '正文缓存',
          value: _fmt(usage.content),
          hint: '正文切块和原始 HTML，删掉后重新打开会再抓一次',
        ),
        _StorageRow(
          label: '译文缓存',
          value: _fmt(usage.translations),
          hint: '段落译文 + 列表标题/摘要译文',
        ),
      ],
      _StorageRow(
        label: '图标缓存',
        value: _fmt(_iconBytes),
        hint: '订阅图标落盘保存，清掉后下次进列表重新获取',
      ),
      _StorageRow(
        label: '图片缓存',
        value: _imageBytes || imageBytes > 0 ? _fmt(imageBytes) : '0 B',
        hint: '本次运行期间的图片解码缓存，退出后释放',
      ),
      if (WebCache.supported)
        _StorageRow(
          label: '网页缓存',
          value: _fmt(_webBytes),
          hint: '内嵌浏览（WebKit）的网页缓存与网站数据（Cookie、本地存储等），清空后网页需重新加载',
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < rows.length; i++) ...[
          if (i > 0) const _Hairline(),
          rows[i],
        ],
        const _Hairline(),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                onPressed: () => _clear(
                  what: '已读文章的正文缓存',
                  run: () => ref.read(dbProvider).clearReadArticleContent(),
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: p.muted,
                  side: BorderSide(color: p.border),
                  visualDensity: VisualDensity.compact,
                ),
                child: const Text('清理已读正文', style: TextStyle(fontSize: 12.5)),
              ),
              OutlinedButton(
                onPressed: () => _clear(
                  what: '已读文章的译文',
                  run: () =>
                      ref.read(dbProvider).clearReadArticleTranslations(),
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: p.muted,
                  side: BorderSide(color: p.border),
                  visualDensity: VisualDensity.compact,
                ),
                child: const Text('清理已读译文', style: TextStyle(fontSize: 12.5)),
              ),
              OutlinedButton(
                onPressed: _clearIcons,
                style: OutlinedButton.styleFrom(
                  foregroundColor: p.muted,
                  side: BorderSide(color: p.border),
                  visualDensity: VisualDensity.compact,
                ),
                child: const Text('清空图标缓存', style: TextStyle(fontSize: 12.5)),
              ),
              OutlinedButton(
                onPressed: _clearImages,
                style: OutlinedButton.styleFrom(
                  foregroundColor: p.muted,
                  side: BorderSide(color: p.border),
                  visualDensity: VisualDensity.compact,
                ),
                child: const Text('清空图片缓存', style: TextStyle(fontSize: 12.5)),
              ),
              if (WebCache.supported)
                OutlinedButton(
                  key: const ValueKey('clear-web-cache'),
                  onPressed: _clearWebCache,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: p.muted,
                    side: BorderSide(color: p.border),
                    visualDensity: VisualDensity.compact,
                  ),
                  child: const Text('清空网页缓存', style: TextStyle(fontSize: 12.5)),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _StorageRow extends StatelessWidget {
  const _StorageRow({required this.label, required this.value, this.hint});

  final String label;
  final String value;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 84,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: p.text,
              ),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(value, style: TextStyle(fontSize: 12.5, color: p.muted)),
                if (hint != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      hint!,
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.5,
                        color: p.muted.withValues(alpha: 0.85),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 主题色：设置页只露一行（当前色 + 名字），弹窗里选预设或自己填色号。
class _AccentColorRow extends ConsumerWidget {
  const _AccentColorRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = AppColors.of(context);
    final accent = ref.watch(accentColorProvider);

    return _HoverRow(
      key: const ValueKey('accent-color-entry'),
      onTap: () => showDialog<void>(
        context: context,
        builder: (_) => const _AccentColorDialog(),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '主题色',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: p.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '强调色，按钮、选中态和图标都跟着它走',
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.45,
                    color: p.muted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            width: 16,
            height: 16,
            decoration: BoxDecoration(
              color: p.accent,
              shape: BoxShape.circle,
              border: Border.all(color: p.border),
            ),
          ),
          const SizedBox(width: 6),
          Text(
            accent == null ? '默认' : formatHexColor(accent),
            style: TextStyle(fontSize: 12.5, color: p.muted),
          ),
          const SizedBox(width: 2),
          Icon(
            Icons.chevron_right_rounded,
            size: 18,
            color: p.muted.withValues(alpha: 0.75),
          ),
        ],
      ),
    );
  }
}

/// 预置的主题色（色名只是方便认，实际存色号）。
/// 0x171717 是内置的「墨黑」，选中它等于恢复默认，深色模式也能各用各的色。
const _accentPresets = <String, int>{
  '墨黑': 0x171717,
  '靛蓝': 0x3F5F7A,
  '松绿': 0x3E6B57,
  '紫藤': 0x6B5578,
  '琥珀': 0x8A5A2B,
  '玫红': 0x8C4258,
  '青灰': 0x4F6B70,
  '石墨': 0x4F5866,
};

const _defaultPresetHex = 0x171717;

class _AccentColorDialog extends ConsumerStatefulWidget {
  const _AccentColorDialog();

  @override
  ConsumerState<_AccentColorDialog> createState() => _AccentColorDialogState();
}

class _AccentColorDialogState extends ConsumerState<_AccentColorDialog> {
  /// 草稿：弹窗里选的色号先只影响预览，点「完成」才真正写进去
  late Color? _draft = ref.read(accentColorProvider);

  late final _ctrl = TextEditingController(
    text: switch (_draft) {
      final c? => formatHexColor(c),
      null => '',
    },
  );
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _applyHex(String raw) {
    final color = parseAccentColor(raw);
    if (color == null) {
      setState(() => _error = '色号要像 #3B5BDB 这样，6 位十六进制');
      return;
    }
    // 填的正好是默认色号就当恢复默认，深浅两套沿用内置配色
    final isDefault =
        formatHexColor(color) ==
        formatHexColor(const Color(0xFF000000 | _defaultPresetHex));
    setState(() {
      _draft = isDefault ? null : color;
      _error = null;
      _ctrl.text = isDefault ? '' : formatHexColor(color);
    });
  }

  void _pickPreset(int value) {
    final isDefault = value == _defaultPresetHex;
    final c = Color(0xFF000000 | value);
    setState(() {
      _draft = isDefault ? null : c;
      _error = null;
      _ctrl.text = isDefault ? '' : formatHexColor(c);
    });
  }

  bool _isSelected(int value, Color? accent) {
    if (value == _defaultPresetHex) return accent == null;
    return accent != null &&
        formatHexColor(accent) == formatHexColor(Color(0xFF000000 | value));
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final accent = _draft;
    final preview = paletteWithAccent(p.brightness, accent);

    return AlertDialog(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      titlePadding: const EdgeInsets.fromLTRB(22, 20, 22, 0),
      contentPadding: const EdgeInsets.fromLTRB(22, 10, 22, 4),
      actionsPadding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Text(
        '主题色',
        style: TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w700,
          color: p.text,
        ),
      ),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '选一个预设，或者填自己的色号。浅色会把颜色压暗一点，'
                '深色会提亮一点，保证看得清。',
                style: TextStyle(fontSize: 12, height: 1.6, color: p.muted),
              ),
              const SizedBox(height: 16),
              _AccentPreview(palette: preview, base: p),
              const SizedBox(height: 20),
              _DialogLabel(p: p, text: '预设'),
              const SizedBox(height: 10),
              LayoutBuilder(
                builder: (context, constraints) {
                  const spacing = 8.0;
                  final cols = constraints.maxWidth >= 320 ? 4 : 3;
                  final w =
                      (constraints.maxWidth - spacing * (cols - 1)) / cols;
                  return Wrap(
                    spacing: spacing,
                    runSpacing: 10,
                    children: [
                      for (final e in _accentPresets.entries)
                        SizedBox(
                          width: w,
                          child: _PresetTile(
                            label: e.key,
                            color: Color(0xFF000000 | e.value),
                            selected: _isSelected(e.value, accent),
                            onTap: () => _pickPreset(e.value),
                          ),
                        ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 20),
              _DialogLabel(p: p, text: '自定义色号'),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('accent-hex-field'),
                      controller: _ctrl,
                      style: const TextStyle(fontSize: 13),
                      decoration: const InputDecoration(
                        hintText: '#3B5BDB',
                        isDense: true,
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 13,
                        ),
                      ),
                      onSubmitted: _applyHex,
                      onTapOutside: (_) => _applyHex(_ctrl.text),
                    ),
                  ),
                  const SizedBox(width: 10),
                  FilledButton(
                    onPressed: () => _applyHex(_ctrl.text),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 13,
                      ),
                    ),
                    child: const Text('应用', style: TextStyle(fontSize: 13)),
                  ),
                ],
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _error!,
                    style: TextStyle(fontSize: 11.5, color: p.accent),
                  ),
                ),
              const SizedBox(height: 4),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('accent-reset'),
          onPressed: () {
            // 也只改草稿，点「完成」才生效
            setState(() {
              _draft = null;
              _error = null;
              _ctrl.text = '';
            });
          },
          child: const Text('恢复默认'),
        ),
        FilledButton(
          key: const ValueKey('accent-done'),
          onPressed: () {
            ref.read(accentColorProvider.notifier).set(_draft);
            Navigator.pop(context);
          },
          child: const Text('完成'),
        ),
      ],
    );
  }
}

class _DialogLabel extends StatelessWidget {
  const _DialogLabel({required this.p, required this.text});

  final AppPalette p;
  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      fontSize: 11.5,
      letterSpacing: 0.6,
      fontWeight: FontWeight.w700,
      color: p.muted,
    ),
  );
}

/// 预览条：用当前选中的主题色画几个典型元素，换色立刻看得到
class _AccentPreview extends StatelessWidget {
  const _AccentPreview({required this.palette, required this.base});

  final AppPalette palette;
  final AppPalette base;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: base.surfaceAlt,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.check_circle_rounded, size: 17, color: palette.accent),
              const SizedBox(width: 8),
              Text(
                '选中的条目',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: palette.accent,
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: palette.accent,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '按钮',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppPalette.contrastRatio(Colors.white, palette.accent) >= 4.5
                        ? Colors.white
                        : const Color(0xFF141414),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(Icons.radio_button_checked, size: 16, color: palette.accent),
              const SizedBox(width: 8),
              Text(
                '单选 · 浏览器',
                style: TextStyle(
                  fontSize: 12,
                  color: palette.accent,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(width: 14),
              Icon(
                Icons.radio_button_unchecked,
                size: 16,
                color: palette.muted,
              ),
              const SizedBox(width: 8),
              Text(
                '单选 · 备用',
                style: TextStyle(fontSize: 12, color: palette.muted),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PresetTile extends StatelessWidget {
  const _PresetTile({
    required this.label,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: AnimatedContainer(
          duration: Motion.hover,
          curve: Motion.colorEase,
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
          decoration: BoxDecoration(
            color: selected
                ? p.accent.withValues(alpha: 0.09)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected
                  ? p.accent.withValues(alpha: 0.55)
                  : p.border.withValues(alpha: 0.8),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                child: selected
                    ? const Icon(
                        Icons.check_rounded,
                        size: 15,
                        color: Colors.white,
                      )
                    : null,
              ),
              const SizedBox(height: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  color: selected ? p.text : p.muted,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ScalePicker extends ConsumerWidget {
  const _ScalePicker();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scale = ref.watch(uiScaleProvider);
    return _PercentStepperRow(
      title: '界面缩放',
      subtitle: '整块界面（文字和排版）一起放大或缩小，适合高分屏 / 坐远一点',
      value: scale,
      min: UiScaleNotifier.min,
      max: UiScaleNotifier.max,
      step: UiScaleNotifier.step,
      fieldKey: const ValueKey('ui-scale-field'),
      decreaseTooltip: '缩小界面',
      increaseTooltip: '放大界面',
      onChanged: (v) => ref.read(uiScaleProvider.notifier).set(v),
    );
  }
}

class _FontSizeRow extends ConsumerWidget {
  const _FontSizeRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scale = ref.watch(readerFontScaleProvider);
    return _PercentStepperRow(
      title: '正文字号',
      subtitle: '只缩放文章正文，界面其他部分不变',
      value: scale,
      min: ReaderFontScaleNotifier.min,
      max: ReaderFontScaleNotifier.max,
      step: ReaderFontScaleNotifier.step,
      fieldKey: const ValueKey('reader-font-size-field'),
      decreaseTooltip: '减小字号',
      increaseTooltip: '增大字号',
      onChanged: (v) => ref.read(readerFontScaleProvider.notifier).set(v),
    );
  }
}

/// 「名称 + 说明 + − / 可手填百分比 / +」的通用步进器。
/// 点击 −/+ 按 step 步进，也可以直接输入百分比，回车或失焦生效。
class _PercentStepperRow extends StatefulWidget {
  const _PercentStepperRow({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.onChanged,
    required this.fieldKey,
    required this.decreaseTooltip,
    required this.increaseTooltip,
  });

  final String title;
  final String subtitle;
  final double value;
  final double min;
  final double max;
  final double step;
  final ValueChanged<double> onChanged;
  final Key fieldKey;
  final String decreaseTooltip;
  final String increaseTooltip;

  @override
  State<_PercentStepperRow> createState() => _PercentStepperRowState();
}

class _PercentStepperRowState extends State<_PercentStepperRow> {
  late final TextEditingController _controller;
  late final FocusNode _focus;

  static int _pct(double scale) => (scale * 100).round();

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: '${_pct(widget.value)}');
    _focus = FocusNode();
    _focus.addListener(_onFocusChange);
  }

  @override
  void didUpdateWidget(covariant _PercentStepperRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value) _sync(widget.value);
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChange);
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onFocusChange() {
    if (!_focus.hasFocus) _commit();
  }

  void _sync(double scale) {
    final text = '${_pct(scale)}';
    if (_controller.text == text) return;
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  /// 读输入框：超范围夹到边界、非法输入恢复原值，返回生效的比例
  double _parse() {
    final v = int.tryParse(_controller.text.trim());
    if (v == null) {
      _sync(widget.value);
      return widget.value;
    }
    final minPct = (widget.min * 100).round();
    final maxPct = (widget.max * 100).round();
    final next = v.clamp(minPct, maxPct) / 100;
    _sync(next);
    return next;
  }

  void _commit() {
    final next = _parse();
    if ((next - widget.value).abs() > 0.0001) widget.onChanged(next);
  }

  void _step(double delta) {
    final base = _parse();
    widget.onChanged((base + delta).clamp(widget.min, widget.max));
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final scale = widget.value;
    final canDec = scale > widget.min + 0.001;
    final canInc = scale < widget.max - 0.001;

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.title,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: p.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  widget.subtitle,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.45,
                    color: p.muted,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: widget.decreaseTooltip,
            onPressed: canDec ? () => _step(-widget.step) : null,
            icon: const Icon(Icons.remove_rounded, size: 18),
            visualDensity: VisualDensity.compact,
          ),
          SizedBox(
            width: 58,
            child: TextField(
              key: widget.fieldKey,
              controller: _controller,
              focusNode: _focus,
              textAlign: TextAlign.center,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.done,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(3),
              ],
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: p.text,
              ),
              decoration: InputDecoration(
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 4,
                  vertical: 8,
                ),
                suffixText: '%',
                suffixStyle: TextStyle(fontSize: 12, color: p.muted),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: p.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: p.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: p.accent, width: 1.2),
                ),
              ),
              onSubmitted: (_) => _focus.unfocus(),
              onTapOutside: (_) => _focus.unfocus(),
            ),
          ),
          IconButton(
            tooltip: widget.increaseTooltip,
            onPressed: canInc ? () => _step(widget.step) : null,
            icon: const Icon(Icons.add_rounded, size: 18),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }
}

/// 正文宽度：设置页只露当前值，点开弹窗里切换自适应 / 拖动滑杆或手填像素
class _ReaderWidthRow extends ConsumerWidget {
  const _ReaderWidthRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = AppColors.of(context);
    final rw = ref.watch(readerWidthProvider);

    return _HoverRow(
      key: const ValueKey('reader-width-entry'),
      onTap: () => showDialog<void>(
        context: context,
        builder: (_) => const _ReaderWidthDialog(),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '正文宽度',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: p.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '控制正文栏最大宽度，可自适应或固定像素',
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.45,
                    color: p.muted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            rw.auto ? '自适应' : '${rw.width.round()} px',
            style: TextStyle(fontSize: 12.5, color: p.muted),
          ),
          const SizedBox(width: 2),
          Icon(
            Icons.chevron_right_rounded,
            size: 18,
            color: p.muted.withValues(alpha: 0.75),
          ),
        ],
      ),
    );
  }
}

class _ReaderWidthDialog extends ConsumerWidget {
  const _ReaderWidthDialog();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = AppColors.of(context);
    final rw = ref.watch(readerWidthProvider);
    final notifier = ref.read(readerWidthProvider.notifier);
    const min = ReaderWidthNotifier.min;
    const max = ReaderWidthNotifier.max;
    const step = ReaderWidthNotifier.step;
    final canDec = rw.width > min + 0.001;
    final canInc = rw.width < max - 0.001;

    return AlertDialog(
      title: const Text(
        '正文宽度',
        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
      contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '自适应宽度',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          color: p.text,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '正文栏铺满可用宽度，不限制最大宽度',
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.45,
                          color: p.muted,
                        ),
                      ),
                    ],
                  ),
                ),
                Switch(value: rw.auto, onChanged: (v) => notifier.setAuto(v)),
              ],
            ),
            const SizedBox(height: 12),
            Opacity(
              opacity: rw.auto ? 0.42 : 1,
              child: IgnorePointer(
                ignoring: rw.auto,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Text(
                          '固定宽度',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            color: p.text,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '${min.round()}–${max.round()} px',
                          style: TextStyle(fontSize: 11.5, color: p.muted),
                        ),
                      ],
                    ),
                    Slider(
                      value: rw.width.clamp(min, max).toDouble(),
                      min: min,
                      max: max,
                      divisions: ((max - min) / step).round(),
                      label: '${rw.width.round()} px',
                      onChanged: (v) => notifier.set(v),
                    ),
                    Row(
                      children: [
                        const Spacer(),
                        IconButton(
                          tooltip: '减小正文宽度',
                          onPressed: canDec
                              ? () => notifier.set(rw.width - step)
                              : null,
                          icon: const Icon(Icons.remove_rounded, size: 20),
                          visualDensity: VisualDensity.compact,
                        ),
                        SizedBox(
                          width: 72,
                          child: _WidthInputField(
                            value: rw.width,
                            onChanged: notifier.set,
                          ),
                        ),
                        IconButton(
                          tooltip: '增大正文宽度',
                          onPressed: canInc
                              ? () => notifier.set(rw.width + step)
                              : null,
                          icon: const Icon(Icons.add_rounded, size: 20),
                          visualDensity: VisualDensity.compact,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('完成'),
        ),
      ],
    );
  }
}

class _WidthInputField extends StatefulWidget {
  const _WidthInputField({required this.value, required this.onChanged});

  final double value;
  final ValueChanged<double> onChanged;

  @override
  State<_WidthInputField> createState() => _WidthInputFieldState();
}

class _WidthInputFieldState extends State<_WidthInputField> {
  late final TextEditingController _controller;
  late final FocusNode _focus;

  static int _px(double width) => width.round();

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: '${_px(widget.value)}');
    _focus = FocusNode();
    _focus.addListener(_onFocusChange);
  }

  @override
  void didUpdateWidget(covariant _WidthInputField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value) _sync(widget.value);
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChange);
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _onFocusChange() {
    if (!_focus.hasFocus) _commit();
  }

  void _sync(double width) {
    final text = '${_px(width)}';
    if (_controller.text == text) return;
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _commit() {
    final v = int.tryParse(_controller.text.trim());
    if (v == null) {
      _sync(widget.value);
      return;
    }
    final next = v
        .clamp(ReaderWidthNotifier.min.round(), ReaderWidthNotifier.max.round())
        .toDouble();
    _sync(next);
    if ((next - widget.value).abs() > 0.001) widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return TextField(
      key: const ValueKey('reader-width-field'),
      controller: _controller,
      focusNode: _focus,
      textAlign: TextAlign.center,
      keyboardType: TextInputType.number,
      textInputAction: TextInputAction.done,
      inputFormatters: [
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(4),
      ],
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: p.text,
      ),
      decoration: InputDecoration(
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        suffixText: 'px',
        suffixStyle: TextStyle(fontSize: 11.5, color: p.muted),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: p.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: p.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: p.accent, width: 1.2),
        ),
      ),
      onSubmitted: (_) => _focus.unfocus(),
      onTapOutside: (_) => _focus.unfocus(),
    );
  }
}

/// 正文字体 / 字号的实时预览：用当前生效的字体与缩放比例渲染样张，
/// 点 −/+ 或换字体时立即变化。
class _ReaderFontPreview extends ConsumerWidget {
  const _ReaderFontPreview();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = AppColors.of(context);
    final font = ref.watch(readingFontProvider);
    final scale = ref.watch(readerFontScaleProvider);
    final previewSize = 17.5 * scale;

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
        decoration: BoxDecoration(
          color: p.surfaceAlt,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: p.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '正文预览',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.4,
                color: p.muted,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '读书是为了遇见更好的自己。Sphinx of black quartz, judge my vow. 0123456789',
              style: TextStyle(
                fontSize: previewSize,
                height: 1.65,
                color: p.text,
                fontFamily: font.family,
                fontFamilyFallback: font.fallback,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FontPicker extends ConsumerWidget {
  const _FontPicker();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = AppColors.of(context);
    final choice = ref.watch(readerFontProvider);
    final custom = ref.watch(customFontProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 0),
          child: Text(
            '正文字体',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
              color: p.text,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
          child: _SegmentedWrap<ReaderFont>(
            options: ReaderFont.values,
            selected: choice,
            labelOf: (f) => f.label,
            onSelected: (f) async {
              ref.read(readerFontProvider.notifier).set(f);
              // 选了「自定义」但还没有可用字体，直接弹选择器
              if (f == ReaderFont.custom && !custom.loaded) {
                await ref.read(customFontProvider.notifier).pickAndLoad();
              }
            },
          ),
        ),
        if (choice == ReaderFont.system)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
            child: _SystemFontRow(palette: p),
          ),
        if (choice == ReaderFont.custom)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
              decoration: BoxDecoration(
                color: p.surfaceAlt,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: p.border),
              ),
              child: Row(
                children: [
                  Icon(
                    custom.loaded
                        ? Icons.check_circle_outline
                        : Icons.text_fields_rounded,
                    size: 16,
                    color: custom.loaded ? p.accent : p.muted,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          custom.loaded
                              ? custom.fileName
                              : (custom.error ?? '还没有选择字体文件'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: custom.error != null ? p.accent : p.text,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          custom.loaded
                              ? '已生效，正文使用这个字体'
                              : '支持 ttf / otf / ttc / woff',
                          style: TextStyle(fontSize: 11, color: p.muted),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    onPressed: () =>
                        ref.read(customFontProvider.notifier).pickAndLoad(),
                    child: Text(
                      custom.loaded ? '更换' : '选择',
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                  if (custom.path != null && custom.path!.isNotEmpty)
                    IconButton(
                      tooltip: '移除',
                      icon: const Icon(Icons.close_rounded, size: 15),
                      onPressed: () =>
                          ref.read(customFontProvider.notifier).clear(),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// 代理填得不对时给一行提示，别让人对着「翻译一直转圈」猜
class _ProxyErrorLine extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = AppColors.of(context);
    final err = Net.parseProxy(ref.watch(proxyProvider)).error;
    if (err == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, size: 13, color: p.accent),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              err,
              style: TextStyle(fontSize: 11.5, height: 1.5, color: p.accent),
            ),
          ),
        ],
      ),
    );
  }
}

class _ProxyField extends ConsumerStatefulWidget {
  @override
  ConsumerState<_ProxyField> createState() => _ProxyFieldState();
}

class _ProxyFieldState extends ConsumerState<_ProxyField> {
  final _ctrl = TextEditingController();
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _ctrl.text = ref.read(proxyProvider);
    _focus.addListener(_onFocusChange);
  }

  /// 失焦即保存：系统返回键收键盘时不会走 onTapOutside
  void _onFocusChange() {
    if (_focus.hasFocus || !mounted) return;
    ref.read(proxyProvider.notifier).set(_ctrl.text);
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChange);
    _focus.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '代理服务器',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
              color: p.text,
            ),
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _ctrl,
            focusNode: _focus,
            onSubmitted: (v) => ref.read(proxyProvider.notifier).set(v),
            onTapOutside: (_) =>
                ref.read(proxyProvider.notifier).set(_ctrl.text),
            style: const TextStyle(fontSize: 13),
            decoration: const InputDecoration(
              hintText: '127.0.0.1:1080（留空则直连）',
              isDense: true,
              contentPadding: EdgeInsets.symmetric(
                horizontal: 11,
                vertical: 10,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// RSSHub 实例：设置页只露当前在用的那个，管理（增删、切换、测试）都挪到弹窗里，
/// 免得十几行实例把设置页撑得老长。
class _RssHubField extends ConsumerStatefulWidget {
  const _RssHubField();

  @override
  ConsumerState<_RssHubField> createState() => _RssHubFieldState();
}

/// 单个实例的连通性探测结果
typedef _Probe = ({bool ok, String note});

class _RssHubFieldState extends ConsumerState<_RssHubField> {
  /// 弹窗里测过的结果带回来，折叠状态下也能看到当前实例活不活
  Map<String, _Probe> _probes = {};
  bool _testing = false;

  Future<void> _manage() async {
    final probes = await showDialog<Map<String, _Probe>>(
      context: context,
      // 点外面不关：取消要能退回原样，别让「点一下空白」半途生效
      barrierDismissible: false,
      builder: (_) => _RssHubInstancesDialog(probes: _probes),
    );
    if (!mounted || probes == null) return;
    setState(() => _probes = probes);
  }

  Future<void> _testActive(String base) async {
    setState(() => _testing = true);
    final r = await _ping(base);
    if (!mounted) return;
    setState(() {
      _testing = false;
      _probes = {..._probes, base: (ok: r.$2, note: r.$3)};
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final config = ref.watch(rssHubConfigProvider);
    final active = config.active;
    final probe = active == null ? null : _probes[active];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 2),
          child: Row(
            children: [
              Icon(
                Icons.radio_button_checked,
                size: 16,
                color: active == null ? p.muted : p.accent,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  active == null
                      ? '还没有实例'
                      : '${Uri.tryParse(active)?.host ?? active}'
                            '${config.instances.length > 1 ? '（共 ${config.instances.length} 个）' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    color: active == null ? p.accent : p.text,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (probe != null) ...[
                const SizedBox(width: 6),
                Icon(
                  probe.ok
                      ? Icons.check_circle_outline_rounded
                      : Icons.error_outline_rounded,
                  size: 13,
                  color: probe.ok ? p.muted : p.accent,
                ),
                const SizedBox(width: 3),
                Flexible(
                  child: Text(
                    probe.note,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: probe.ok ? p.muted : p.accent,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
          child: Wrap(
            spacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton(
                onPressed: _testing || active == null
                    ? null
                    : () => _testActive(active),
                child: Text(
                  _testing ? '测试中…' : '测试',
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
              TextButton(
                onPressed: _manage,
                child: const Text('管理实例', style: TextStyle(fontSize: 12.5)),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 实例管理弹窗：切换、增删、测连通性、恢复官方列表都在这里。
/// 列表分两组：「我添加的」归用户管，「官方列表」归刷新管，互不影响。
class _RssHubInstancesDialog extends ConsumerStatefulWidget {
  const _RssHubInstancesDialog({required this.probes});

  final Map<String, _Probe> probes;

  @override
  ConsumerState<_RssHubInstancesDialog> createState() =>
      _RssHubInstancesDialogState();
}

class _RssHubInstancesDialogState
    extends ConsumerState<_RssHubInstancesDialog> {
  final _ctrl = TextEditingController();
  late Map<String, _Probe> _probes = {...widget.probes};

  /// 打开弹窗时的样子：「取消」要能原样退回去。
  /// 必须在 initState 里取——late 是懒初始化的，等点到「取消」时再取
  /// 拿到的就是改完后的状态，等于没回滚。
  late final RssHubConfig _snapshot;

  @override
  void initState() {
    super.initState();
    _snapshot = ref.read(rssHubConfigProvider);
  }

  String? _hint;
  bool _busy = false;
  bool _testing = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  RssHubConfig get _config => ref.read(rssHubConfigProvider);

  void _add() {
    final raw = _ctrl.text.trim();
    if (raw.isEmpty) return;
    final r = ref.read(rssHubConfigProvider.notifier).add(raw);
    setState(() {
      if (r.invalid.isNotEmpty) {
        _hint = '地址不对：${r.invalid.join('、')}';
      } else {
        _ctrl.clear();
        _hint = r.moved > 0 ? '已加上并选用，${r.moved} 个订阅切过去了' : '已加上并选用';
      }
    });
  }

  void _select(String base) {
    final moved = ref.read(rssHubConfigProvider.notifier).select(base);
    setState(() {
      _hint = moved > 0
          ? '已切到 ${Uri.tryParse(base)?.host ?? base}，$moved 个订阅跟着换过去了'
          : '已切到 ${Uri.tryParse(base)?.host ?? base}';
    });
  }

  /// [mine]：删的是不是「我添加的」。官方列表里的删掉只是藏起来，
  /// 刷新时不再加回来，想放回用「恢复官方列表」。
  void _remove(String base, {required bool mine}) {
    final moved = ref.read(rssHubConfigProvider.notifier).remove(base);
    setState(() {
      _probes.remove(base);
      final tail = moved > 0 ? '，$moved 个订阅切到了别的实例' : '';
      _hint = mine ? '已删除$tail' : '已移出列表，刷新不会再加回来$tail';
    });
  }

  void _cancel() {
    ref.read(rssHubConfigProvider.notifier).restore(_snapshot);
    Navigator.pop(context);
  }

  Future<void> _reset() async {
    setState(() {
      _busy = true;
      _hint = null;
      _probes = {};
    });
    final error = await ref.read(rssHubConfigProvider.notifier).reset();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _hint = error == null
          ? '已恢复官方列表，自己添加的没动'
          : '已放回之前删掉的官方实例；官方文档拉不到（$error），列表还是上次拉的';
    });
  }

  Future<void> _test() async {
    final list = _config.instances;
    if (list.isEmpty) {
      setState(() => _hint = '先加一个实例地址');
      return;
    }
    setState(() {
      _testing = true;
      _probes = {};
      _hint = null;
    });
    final out = await Future.wait(list.map(_ping));
    if (!mounted) return;
    setState(() {
      _testing = false;
      _probes = {for (final r in out) r.$1: (ok: r.$2, note: r.$3)};
    });
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // 返回键也按「取消」处理，别留下改了一半的配置
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _cancel();
      },
      child: _dialog(context),
    );
  }

  Widget _dialog(BuildContext context) {
    final p = AppColors.of(context);
    final db = ref.watch(dbProvider);
    final config = ref.watch(rssHubConfigProvider);
    final active = config.active;
    final fetchedAt = ref.read(rssHubConfigProvider.notifier).fetchedAt(db);
    final source = fetchedAt == null
        ? '官方列表还没跟官方对过，先用内置的；自己添加的不受刷新影响'
        : '官方列表${relativeTime(fetchedAt)}跟官方对过一次，每天自动更新；'
              '自己添加的不受影响';
    // 正在用的排各自那组的最前，其余保持原顺序
    List<String> ordered(Iterable<String> list) {
      final all = list.toList();
      return active == null || !all.contains(active)
          ? all
          : [active, ...all.where((b) => b != active)];
    }

    final mine = ordered(config.mine);
    final remote = ordered(
      config.remote.where(
        (b) => !config.mine.contains(b) && !config.hidden.contains(b),
      ),
    );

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
            // 标题钉在顶部，不跟着内容滚走
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
              child: Text(
                'RSSHub 实例',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: p.text,
                ),
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '同一时刻只用一个。点一行就切过去，已有订阅的地址会一起换。',
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.6,
                        color: p.muted,
                      ),
                    ),
                    const SizedBox(height: 10),
                    _GroupLabel('我添加的', mine.length),
                    for (final base in mine)
                      _RssHubInstanceRow(
                        base: base,
                        selected: base == active,
                        probe: _probes[base],
                        busy: _busy,
                        onSelect: () => _select(base),
                        onRemove: () => _remove(base, mine: true),
                      ),
                    if (mine.isEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(6, 0, 6, 4),
                        child: Text(
                          '还没有。自建、内网的实例在下面填地址加进来',
                          style: TextStyle(fontSize: 11.5, color: p.muted),
                        ),
                      ),
                    const SizedBox(height: 12),
                    _GroupLabel('官方列表', remote.length),
                    for (final base in remote)
                      _RssHubInstanceRow(
                        base: base,
                        selected: base == active,
                        probe: _probes[base],
                        busy: _busy,
                        onSelect: () => _select(base),
                        onRemove: () => _remove(base, mine: false),
                        removeTooltip: '移出列表（刷新时不再加回来）',
                      ),
                    if (remote.isEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(6, 0, 6, 4),
                        child: Text(
                          '官方列表都移出去了，点下面「恢复官方列表」可以放回来',
                          style: TextStyle(fontSize: 11.5, color: p.muted),
                        ),
                      ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _ctrl,
                            onSubmitted: (_) => _add(),
                            style: const TextStyle(fontSize: 13),
                            decoration: const InputDecoration(
                              hintText: '加一个：rsshub.app / 127.0.0.1:1200',
                              isDense: true,
                              contentPadding: EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 10,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: _busy ? null : _add,
                          child: const Text(
                            '添加',
                            style: TextStyle(fontSize: 12.5),
                          ),
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        TextButton(
                          onPressed: _busy || _testing ? null : _test,
                          child: Text(
                            _testing ? '测试中…' : '测试连通性',
                            style: const TextStyle(fontSize: 12.5),
                          ),
                        ),
                        TextButton(
                          onPressed: _busy || _testing ? null : _reset,
                          child: Text(
                            _busy ? '获取中…' : '恢复官方列表',
                            style: const TextStyle(fontSize: 12.5),
                          ),
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(6, 0, 6, 0),
                      child: Text(
                        source,
                        style: TextStyle(fontSize: 11, color: p.muted),
                      ),
                    ),
                    if (_hint != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
                        child: Text(
                          _hint!,
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 1.5,
                            color: p.muted,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: _busy ? null : _cancel,
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 6),
                  FilledButton(
                    onPressed: () => Navigator.pop(context, _probes),
                    child: const Text('完成'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 探测连通性：打实例的 /healthz
///
/// 只看「能不能拿到 2xx」：rsshub.app 被 Cloudflare 拦的时候 /healthz 也回 403，
/// 以前把 <500 都当 OK，结果测试一片绿、拉订阅一片红。
Future<(String, bool, String)> _ping(String base) async {
  final watch = Stopwatch()..start();
  try {
    final res = await Net.client
        .get(Uri.parse('${RssHub.stripSlash(base)}/healthz'))
        .timeout(const Duration(seconds: 12));
    watch.stop();
    final ok = res.statusCode >= 200 && res.statusCode < 300;
    final hint = switch (res.statusCode) {
      401 || 403 => '被拦，换实例',
      404 => '没有 /healthz，不确定',
      final c when c >= 500 => '服务器出错',
      _ => null,
    };
    final ms = watch.elapsedMilliseconds;
    return (
      base,
      ok,
      'HTTP ${res.statusCode}${hint == null ? '' : ' · $hint'} · ${ms}ms',
    );
  } catch (_) {
    return (base, false, '连不上');
  }
}

/// 弹窗里一组实例的小标题：靠字号和颜色分出层级，不画线
class _GroupLabel extends StatelessWidget {
  const _GroupLabel(this.title, int count)
    : label = count > 0 ? '$title · $count' : title;

  final String title;
  final String label;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 0, 6, 2),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          letterSpacing: 0.4,
          fontWeight: FontWeight.w700,
          color: p.muted,
        ),
      ),
    );
  }
}

/// 一个实例一行：单选 + 地址 + 探测结果 + 删除（在行尾）
class _RssHubInstanceRow extends StatefulWidget {
  const _RssHubInstanceRow({
    required this.base,
    required this.selected,
    required this.probe,
    required this.busy,
    required this.onSelect,
    required this.onRemove,
    this.removeTooltip = '删除',
  });

  final String base;
  final bool selected;
  final _Probe? probe;
  final bool busy;
  final VoidCallback onSelect;

  /// null = 不显示删除按钮
  final VoidCallback? onRemove;

  /// 删除按钮的提示：官方列表里的删掉只是藏起来，文案要说明白
  final String removeTooltip;

  @override
  State<_RssHubInstanceRow> createState() => _RssHubInstanceRowState();
}

class _RssHubInstanceRowState extends State<_RssHubInstanceRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final base = widget.base;
    final selected = widget.selected;
    final probe = widget.probe;
    final busy = widget.busy;
    final onRemove = widget.onRemove;
    final bg = selected
        ? p.accent.withValues(alpha: _hover ? 0.09 : 0.06)
        : (_hover ? p.accent.withValues(alpha: 0.045) : Colors.transparent);
    return InkWell(
      onTap: busy ? null : widget.onSelect,
      onHover: busy
          ? null
          : (v) {
              if (_hover != v) setState(() => _hover = v);
            },
      borderRadius: BorderRadius.circular(6),
      child: AnimatedContainer(
        duration: Motion.hover,
        curve: Motion.colorEase,
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: selected
                ? p.accent.withValues(alpha: 0.35)
                : Colors.transparent,
          ),
        ),
        child: Row(
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              size: 16,
              color: selected ? p.accent : p.muted,
            ),
            const SizedBox(width: 8),
            // 地址和探测结果一起占满中间，删除按钮就永远贴在同一位置
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      Uri.tryParse(base)?.host ?? base,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: selected ? p.text : p.muted,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                  ),
                  if (probe != null) ...[
                    const SizedBox(width: 6),
                    Icon(
                      probe.ok
                          ? Icons.check_circle_outline_rounded
                          : Icons.error_outline_rounded,
                      size: 13,
                      color: probe.ok ? p.muted : p.accent,
                    ),
                    const SizedBox(width: 3),
                    Flexible(
                      child: Text(
                        probe.note,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: probe.ok ? p.muted : p.accent,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (onRemove != null)
              IconButton(
                onPressed: busy ? null : onRemove,
                visualDensity: VisualDensity.compact,
                iconSize: 15,
                tooltip: widget.removeTooltip,
                icon: Icon(Icons.close_rounded, size: 15, color: p.muted),
              ),
          ],
        ),
      ),
    );
  }
}

/// 站点匹配规则的状态 + 手动更新入口。
/// 这份规则就是「粘一个网页地址，能变出哪些 RSSHub 订阅」的来源。
class _RssHubRulesRow extends ConsumerStatefulWidget {
  const _RssHubRulesRow();

  @override
  ConsumerState<_RssHubRulesRow> createState() => _RssHubRulesRowState();
}

class _RssHubRulesRowState extends ConsumerState<_RssHubRulesRow> {
  late int _count = RssHubRules.cachedCount(ref.read(dbProvider));
  late DateTime? _at = RssHubRules.fetchedAt(ref.read(dbProvider));
  bool _busy = false;
  String? _error;
  String? _ok;

  RssHubRules _service() {
    final config = ref.read(rssHubConfigProvider);
    final active = config.active;
    return RssHubRules(
      ref.read(dbProvider),
      // 当前在用的实例排最前：规则也是从它那儿拉
      instances: [?active, ...config.instances.where((b) => b != active)],
    );
  }

  void _reload() {
    final db = ref.read(dbProvider);
    _count = RssHubRules.cachedCount(db);
    _at = RssHubRules.fetchedAt(db);
  }

  Future<void> _update() async {
    setState(() {
      _busy = true;
      _error = null;
      _ok = null;
    });
    final n = await _service().refresh();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _reload();
      if (n < 0) _error = '拉不到站点规则：实例和代理都不通，可以手动导入（见下）';
    });
  }

  Future<void> _import() async {
    final n = await showDialog<int>(
      context: context,
      builder: (_) => _RssHubRulesImportDialog(service: _service()),
    );
    if (n == null || !mounted) return;
    setState(() {
      _reload();
      _error = null;
      _ok = '已导入 $n 个站点的规则';
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final when = _at == null ? '' : '${relativeTime(_at!)}更新';
    final ruleUrl = RssHubRules.suggestedUrl(
      ref.read(dbProvider),
      ref.read(rssHubConfigProvider).active,
    );
    final text = _count == 0
        ? '站点匹配规则还没下载：粘网页地址时不会给出 RSSHub 建议'
        : '站点匹配规则：$_count 个站点${when.isEmpty ? '' : ' · $when'}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  text,
                  style: TextStyle(fontSize: 11.5, height: 1.5, color: p.muted),
                ),
              ),
              TextButton(
                onPressed: _busy ? null : _import,
                child: const Text('导入', style: TextStyle(fontSize: 12)),
              ),
              TextButton(
                onPressed: _busy ? null : _update,
                child: Text(
                  _busy ? '下载中…' : (_count == 0 ? '下载' : '更新'),
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
          if (ruleUrl != null)
            Row(
              children: [
                Expanded(
                  child: SelectableText(
                    ruleUrl,
                    maxLines: 1,
                    style: TextStyle(fontSize: 11, color: p.muted),
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  iconSize: 14,
                  tooltip: '复制规则地址',
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: ruleUrl));
                    if (!mounted) return;
                    setState(() => _ok = '规则地址已复制');
                  },
                  icon: Icon(Icons.copy_rounded, size: 14, color: p.muted),
                ),
              ],
            ),
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(fontSize: 11.5, height: 1.5, color: p.accent),
            ),
          if (_ok != null)
            Text(
              _ok!,
              style: TextStyle(fontSize: 11.5, height: 1.5, color: p.muted),
            ),
        ],
      ),
    );
  }
}

/// 手动导入站点规则：粘 JSON，或者粘一个能取到 JSON 的地址
class _RssHubRulesImportDialog extends StatefulWidget {
  const _RssHubRulesImportDialog({required this.service});

  final RssHubRules service;

  @override
  State<_RssHubRulesImportDialog> createState() =>
      _RssHubRulesImportDialogState();
}

class _RssHubRulesImportDialogState extends State<_RssHubRulesImportDialog> {
  final _ctrl = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim();
    if (text == null || text.isEmpty) {
      setState(() => _error = '剪贴板里没有文本');
      return;
    }
    setState(() {
      _ctrl.text = text;
      _error = null;
    });
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final n = await widget.service.importRules(_ctrl.text);
      if (!mounted) return;
      Navigator.pop(context, n);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e is RssHubRulesException ? e.message : '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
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
            // 标题钉在顶部，不跟着内容滚走
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 20, 22, 0),
              child: Text(
                '导入站点规则',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: p.text,
                ),
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(22, 14, 22, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '粘实例 `/api/radar/rules` 返回的 JSON；也可以粘一个能取到它的地址'
                      '（自己的镜像、带 key 的实例地址都行，之后更新会优先用它）。',
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.6,
                        color: p.muted,
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: _ctrl,
                      minLines: 6,
                      maxLines: 12,
                      style: const TextStyle(fontSize: 12, height: 1.5),
                      decoration: const InputDecoration(
                        hintText:
                            'https://my.rsshub/api/radar/rules\n或直接粘 JSON',
                        isDense: true,
                        contentPadding: EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 10,
                        ),
                      ),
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
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
              // OverflowBar：一行放得下就靠右排，小屏 / 大字号下自动换行，不会溢出
              child: OverflowBar(
                alignment: MainAxisAlignment.end,
                overflowAlignment: OverflowBarAlignment.end,
                spacing: 6,
                overflowSpacing: 6,
                children: [
                  TextButton(
                    onPressed: _busy ? null : _paste,
                    child: const Text(
                      '从剪贴板粘贴',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                  TextButton(
                    onPressed: _busy ? null : () => Navigator.pop(context),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: _busy
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('导入'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 「系统」字体：显示当前选中的字体 + 打开系统字体列表挑一个。
/// 拿不到列表（移动端）就不显示选择按钮，直接用系统字体。
class _SystemFontRow extends ConsumerStatefulWidget {
  const _SystemFontRow({required this.palette});

  final AppPalette palette;

  @override
  ConsumerState<_SystemFontRow> createState() => _SystemFontRowState();
}

class _SystemFontRowState extends ConsumerState<_SystemFontRow> {
  late final Future<List<String>> _fonts = SystemFonts.list();

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final current = ref.watch(readerFontFamilyProvider);
    return FutureBuilder<List<String>>(
      future: _fonts,
      builder: (context, snapshot) {
        final hasList = (snapshot.data ?? const <String>[]).isNotEmpty;
        return _row(
          p,
          current,
          scale: ref.watch(readerFontScaleProvider),
          selectable: hasList,
        );
      },
    );
  }

  Widget _row(
    AppPalette p,
    String? current, {
    required double scale,
    required bool selectable,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: p.surfaceAlt,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              current ?? '未选择（跟随系统默认）',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                color: p.text,
                fontFamily: current,
              ),
            ),
          ),
          if (selectable) ...[
            const SizedBox(width: 8),
            TextButton(
              onPressed: () async {
                final picked = await showDialog<String>(
                  context: context,
                  builder: (_) =>
                      _SystemFontDialog(initial: current, scale: scale),
                );
                if (picked == null) return;
                ref.read(readerFontFamilyProvider.notifier).set(picked);
              },
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                foregroundColor: p.text,
              ),
              child: const Text('选择字体', style: TextStyle(fontSize: 12.5)),
            ),
          ] else if (current != null) ...[
            // 拿不到列表但之前选过：至少能清掉回到系统默认
            const SizedBox(width: 8),
            TextButton(
              onPressed: () =>
                  ref.read(readerFontFamilyProvider.notifier).set(''),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                foregroundColor: p.muted,
              ),
              child: const Text('用系统默认', style: TextStyle(fontSize: 12.5)),
            ),
          ],
        ],
      ),
    );
  }
}

/// 顶部的字体预览：同一个字体给几种样例，方便判断中英文和数字的效果
class _FontPreview extends StatelessWidget {
  const _FontPreview({
    required this.name,
    required this.palette,
    this.scale = 1.0,
  });

  final String? name;
  final AppPalette palette;
  final double scale;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final family = name;
    // 高度跟着字号一起变，免得放大后被裁掉
    final height = 104.0 + (scale - 1.0) * 44.0;
    return Container(
      width: double.infinity,
      // 高度按字号算好：不同字体的行高差别很大，不固定的话预览区会跳
      height: height,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: p.surfaceAlt,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: p.border),
      ),
      clipBehavior: Clip.hardEdge,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            family ?? '把鼠标停在字体名上试试',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5 * scale,
              color: p.muted,
              fontFamily: family,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '墨读RSS · 二〇二六',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 19 * scale,
              height: 1.3,
              color: p.text,
              fontFamily: family,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            'The quick brown fox jumps over 13 lazy dogs.',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13.5 * scale,
              height: 1.4,
              color: p.text,
              fontFamily: family,
            ),
          ),
        ],
      ),
    );
  }
}

/// 系统字体列表：每个名字用它自己的字体渲染，能直接看效果
class _SystemFontDialog extends StatefulWidget {
  const _SystemFontDialog({this.initial, this.scale = 1.0});

  final String? initial;
  final double scale;

  @override
  State<_SystemFontDialog> createState() => _SystemFontDialogState();
}

class _SystemFontDialogState extends State<_SystemFontDialog> {
  final _query = TextEditingController();

  /// 过滤结果缓存：关键字没变就不重复算（字体动辄两三千条）
  List<String> _cache = const [];
  String _cacheKey = '';
  List<String> _all = const [];

  List<String> _filtered(List<String> all) {
    final keyword = _query.text.trim().toLowerCase();
    if (identical(all, _all) && keyword == _cacheKey) return _cache;
    _all = all;
    _cacheKey = keyword;
    _cache = keyword.isEmpty
        ? all
        : [
            for (final f in all)
              if (f.toLowerCase().contains(keyword)) f,
          ];
    return _cache;
  }

  late final Future<List<String>> _fonts = SystemFonts.list();

  /// 用字体本身预览名字：每预览一个字体都要真的加载字体文件，
  /// 大量 CJK 字体几十 MB，滑一下滚条就同时加载十几个，直接卡死。
  /// 所以默认只用默认字体显示，鼠标停在某一行才预览那一个。
  String? _preview;

  /// 点击选中的字体，点「应用」才真正生效
  late String? _selected = widget.initial;

  /// 悬停预览要等一下：拖着滚动条划过一排字体时不该挨个加载字体文件
  Timer? _hoverTimer;

  @override
  void dispose() {
    _hoverTimer?.cancel();
    _query.dispose();
    super.dispose();
  }

  /// 鼠标停在某行：只更新顶部预览区，不动行里的字
  void _onHover(String name) {
    _hoverTimer?.cancel();
    if (_preview == name) return;
    _hoverTimer = Timer(const Duration(milliseconds: 120), () {
      if (mounted) setState(() => _preview = name);
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return AlertDialog(
      title: const Text(
        '选择字体',
        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
      contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      content: SizedBox(
        width: 420,
        height: 420,
        child: Column(
          children: [
            TextField(
              controller: _query,
              autofocus: true,
              style: const TextStyle(fontSize: 13.5),
              decoration: const InputDecoration(
                isDense: true,
                hintText: '搜索字体名…',
                prefixIcon: Icon(Icons.search, size: 18),
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            _FontPreview(
              name: _preview ?? _selected,
              palette: p,
              scale: widget.scale,
            ),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '鼠标停在某行，上面显示它的效果；点一下选中，再点「应用」',
                style: TextStyle(fontSize: 11.5, color: p.muted),
              ),
            ),
            Expanded(
              child: FutureBuilder<List<String>>(
                future: _fonts,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            '正在读取系统字体…',
                            style: TextStyle(fontSize: 12, color: p.muted),
                          ),
                        ],
                      ),
                    );
                  }
                  final list = _filtered(snapshot.data ?? const <String>[]);
                  if (list.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.all(20),
                      child: Text(
                        (snapshot.data ?? const <String>[]).isEmpty
                            ? '这台机器拿不到字体列表，直接用系统字体。'
                            : '没找到匹配的字体',
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.6,
                          color: p.muted,
                        ),
                      ),
                    );
                  }
                  // ListView.builder 本身就是虚拟滚动：只构建可见的十几行，
                  // 字体再多也只是一份字符串列表，不会一次铺出来
                  return ListView.builder(
                    itemCount: list.length,
                    itemBuilder: (context, i) {
                      final name = list[i];
                      final active = name == _selected;
                      return MouseRegion(
                        onEnter: (_) => _onHover(name),
                        child: InkWell(
                          onTap: () => setState(() => _selected = name),
                          splashColor: p.accent.withValues(alpha: 0.06),
                          highlightColor: p.accent.withValues(alpha: 0.07),
                          child: AnimatedContainer(
                            duration: Motion.hover,
                            curve: Motion.colorEase,
                            decoration: BoxDecoration(
                              color: active
                                  ? p.accent.withValues(alpha: 0.08)
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: active
                                    ? p.accent.withValues(alpha: 0.35)
                                    : Colors.transparent,
                              ),
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 8,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 15,
                                      color: p.text,
                                      // 行里始终用默认字体：换字体要加载字体文件，
                                      // 拖动滚动条会批量加载，直接卡死
                                      fontFamily: null,
                                    ),
                                  ),
                                ),
                                if (active)
                                  Icon(Icons.check, size: 16, color: p.accent),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, ''),
          child: const Text('用系统默认'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        const SizedBox(width: 6),
        FilledButton(
          onPressed: () => Navigator.pop(context, _selected ?? ''),
          child: const Text('应用'),
        ),
      ],
    );
  }
}

/// 设置内容左对齐，两侧留固定 padding，宽度铺满
class _SettingsBody extends StatelessWidget {
  const _SettingsBody({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 32),
      children: children,
    );
  }
}

/// 卡片内相邻行的 hairline 分隔线：比卡片边框更淡（Magpie 的 `line-2`），
/// 左右缩进一点，让卡片边缘保持干净。
class _Hairline extends StatelessWidget {
  const _Hairline();

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Container(height: 1, color: p.border.withValues(alpha: 0.55)),
    );
  }
}

/// 可点击行的统一反馈：hover 底色淡入（Motion.hover + colorEase）、
/// 按下加深并轻微下沉，不画涟漪。对齐 Magpie 的行手感。
class _HoverRow extends StatefulWidget {
  const _HoverRow({
    super.key,
    required this.child,
    this.onTap,
    this.padding = const EdgeInsets.fromLTRB(14, 10, 12, 10),
    this.selected = false,
  });

  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;
  final bool selected;

  @override
  State<_HoverRow> createState() => _HoverRowState();
}

const _activateShortcuts = <ShortcutActivator, Intent>{
  SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
  SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
  SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
};

Map<Type, Action<Intent>> _activateActions(VoidCallback onActivate) => {
  ActivateIntent: CallbackAction<ActivateIntent>(
    onInvoke: (_) {
      onActivate();
      return null;
    },
  ),
};

class _HoverRowState extends State<_HoverRow> {
  bool _hover = false;
  bool _focused = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final enabled = widget.onTap != null;
    final base = widget.selected
        ? p.accent.withValues(alpha: 0.06)
        : Colors.transparent;
    final bg = !enabled
        ? base
        : _down
        ? p.accent.withValues(alpha: 0.10)
        : _hover || _focused
        ? p.accent.withValues(alpha: widget.selected ? 0.09 : 0.045)
        : base;

    Widget row = AnimatedContainer(
      duration: Motion.hover,
      curve: Motion.colorEase,
      color: bg,
      foregroundDecoration: _focused
          ? BoxDecoration(
              border: Border.all(color: p.accent.withValues(alpha: 0.55)),
            )
          : null,
      padding: widget.padding,
      child: widget.child,
    );
    if (!enabled) return row;

    // 整行铺满卡片，按压缩放会露出白边（点击瞬间很难看），只保留底色反馈
    row = Semantics(button: true, onTap: widget.onTap, child: row);
    row = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _down = true),
      onTapUp: (_) => setState(() => _down = false),
      onTapCancel: () => setState(() => _down = false),
      onTap: widget.onTap,
      child: row,
    );
    return FocusableActionDetector(
      mouseCursor: SystemMouseCursors.click,
      onShowFocusHighlight: (v) => setState(() => _focused = v),
      shortcuts: _activateShortcuts,
      actions: _activateActions(widget.onTap!),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: row,
      ),
    );
  }
}

/// 设置项统一放进圆角卡片里（Magpie `.list`）：12px 圆角、1px hairline
/// 边框、无阴影，组内行之间用淡分隔线隔开。
class _Card extends StatelessWidget {
  const _Card(this.p, {required this.children});
  final AppPalette p;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) const _Hairline(),
              children[i],
            ],
          ],
        ),
      ),
    );
  }
}

class _SettingsEntry extends StatelessWidget {
  const _SettingsEntry({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return _HoverRow(
      onTap: onTap,
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: p.surfaceAlt,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, size: 16, color: p.text),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: p.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.45,
                    color: p.muted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Icon(
            Icons.chevron_right_rounded,
            size: 18,
            color: p.muted.withValues(alpha: 0.75),
          ),
        ],
      ),
    );
  }
}

/// 卡片外的分组标题（Magpie `.row-head`）：小号、字距略开、muted。
class _Section extends StatelessWidget {
  const _Section(this.p, this.title, {super.key});
  final AppPalette p;
  final String title;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
    child: Text(
      title,
      style: TextStyle(
        fontSize: 11,
        letterSpacing: 0.7,
        fontWeight: FontWeight.w600,
        color: p.muted,
      ),
    ),
  );
}

/// 单选圆点：小圆环 + 选中实心点，比大号 check 图标更克制。
class _RadioDot extends StatelessWidget {
  const _RadioDot({required this.selected});
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return AnimatedContainer(
      duration: Motion.hover,
      curve: Motion.colorEase,
      width: 16,
      height: 16,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? p.accent : Colors.transparent,
        border: Border.all(
          color: selected ? p.accent : p.border.withValues(alpha: 0.9),
          width: 1.5,
        ),
      ),
      child: selected
          ? Center(
              child: Container(
                width: 5,
                height: 5,
                decoration: BoxDecoration(
                  color: p.surface,
                  shape: BoxShape.circle,
                ),
              ),
            )
          : null,
    );
  }
}

/// Magpie `.seg` 风格的单段按钮：选中态是带轻阴影/hairline 的 thumb，
/// 未选中只有文字，悬停文字/底色微亮。
/// 带滑动 thumb 的分段控件：选中项切换时白色 pill 用弹簧滑过去。
class _SlidingSegmented extends StatefulWidget {
  const _SlidingSegmented({
    required this.labels,
    required this.selectedIndex,
    required this.onSelected,
    required this.wrap,
  });

  final List<String> labels;
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final bool wrap;

  @override
  State<_SlidingSegmented> createState() => _SlidingSegmentedState();
}

class _SlidingSegmentedState extends State<_SlidingSegmented>
    with SingleTickerProviderStateMixin {
  final _stackKey = GlobalKey();
  final _keys = <GlobalKey>[];
  late final AnimationController _ctrl;
  Rect? _from;
  Rect? _to;
  bool _visible = false;
  bool _animating = false;
  int? _pendingFrom;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: Motion.slideDuration)
      ..addStatusListener((status) {
        if (status != AnimationStatus.completed) return;
        // 不把 _from 清空：选中 pill 静止时还要靠它画出来
        _animating = false;
      });
  }

  @override
  void didUpdateWidget(covariant _SlidingSegmented old) {
    super.didUpdateWidget(old);
    if (old.selectedIndex != widget.selectedIndex) {
      _pendingFrom = old.selectedIndex;
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  GlobalKey _keyAt(int i) {
    while (_keys.length <= i) {
      _keys.add(GlobalKey());
    }
    return _keys[i];
  }

  Rect? _rectFor(int i) {
    if (i < 0 || i >= _keys.length) return null;
    final stackBox =
        _stackKey.currentContext?.findRenderObject() as RenderBox?;
    final box = _keys[i].currentContext?.findRenderObject() as RenderBox?;
    if (stackBox == null || !stackBox.attached) return null;
    if (box == null || !box.attached) return null;
    final topLeft = box.localToGlobal(Offset.zero, ancestor: stackBox);
    final raw = topLeft & box.size;
    // 按钮整体高 40，选中 pill 是中间 32 高，上下各缩进 4
    return Rect.fromLTRB(raw.left, raw.top + 4, raw.right, raw.bottom - 4);
  }

  void _sync() {
    if (!mounted) return;
    final oldSelected = _pendingFrom;
    _pendingFrom = null;
    final next = _rectFor(widget.selectedIndex);
    if (next == null) return;
    if (!_visible) {
      _from = next;
      _to = next;
      _visible = true;
      _animating = false;
      _ctrl.value = 1;
      setState(() {});
      return;
    }
    if (oldSelected != null && oldSelected != widget.selectedIndex) {
      final current = (_animating && _from != null && _to != null)
          ? Rect.lerp(_from, _to, Motion.slideSpring.transform(_ctrl.value))!
          : (_to ?? next);
      _from = current;
      _to = next;
      _animating = true;
      _ctrl.forward(from: 0);
      setState(() {});
    } else if (_to != next) {
      // 布局变化（窗口缩放、换行）：直接贴到新位置，不做慢动画
      _from = next;
      _to = next;
      _animating = false;
      _ctrl.value = 1;
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
    final buttons = <Widget>[
      for (var i = 0; i < widget.labels.length; i++)
        KeyedSubtree(
          key: _keyAt(i),
          child: _SegButton(
            label: widget.labels[i],
            selected: i == widget.selectedIndex,
            onTap: () => widget.onSelected(i),
          ),
        ),
    ];
    final layout = widget.wrap
        ? Wrap(spacing: 2, runSpacing: 0, children: buttons)
        : Row(mainAxisSize: MainAxisSize.min, children: buttons);
    return Stack(
      key: _stackKey,
      clipBehavior: Clip.none,
      children: [
        if (_visible && _from != null && _to != null)
          AnimatedBuilder(
            animation: _ctrl,
            builder: (context, _) {
              final t = Motion.slideSpring.transform(_ctrl.value);
              final rect = Rect.lerp(_from, _to, t)!;
              return Positioned(
                left: rect.left,
                top: rect.top,
                width: rect.width,
                height: rect.height,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: p.surface,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: p.border.withValues(alpha: 0.85),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: p.brightness == Brightness.dark
                                ? 0.28
                                : 0.06,
                          ),
                          blurRadius: 2,
                          offset: const Offset(0, 1),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        layout,
      ],
    );
  }
}

class _SegButton extends StatefulWidget {
  const _SegButton({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_SegButton> createState() => _SegButtonState();
}

class _SegButtonState extends State<_SegButton> {
  bool _hover = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    Widget target = SizedBox(
      height: 40,
      child: PressScale(
        scale: 0.96,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: AnimatedContainer(
            duration: Motion.hover,
            curve: Motion.colorEase,
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              // 选中态的白底/边框/阴影由外层的滑动 thumb 统一绘制
              color: _hover || _focused
                  ? p.accent.withValues(alpha: 0.045)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
              border: _focused
                  ? Border.all(
                      color: p.accent.withValues(alpha: 0.7),
                      width: 1.5,
                    )
                  : null,
            ),
            child: Center(
              widthFactor: 1,
              child: Text(
                widget.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: widget.selected ? FontWeight.w600 : FontWeight.w400,
                  color: widget.selected ? p.text : p.muted,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    target = Semantics(button: true, selected: widget.selected, child: target);
    return FocusableActionDetector(
      mouseCursor: SystemMouseCursors.click,
      onShowFocusHighlight: (v) => setState(() => _focused = v),
      shortcuts: _activateShortcuts,
      actions: _activateActions(widget.onTap),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: target,
        ),
      ),
    );
  }
}

/// 分段控件 track（Magpie `.seg` 的灰底 + 白 thumb）。
class _Segmented<T> extends StatelessWidget {
  const _Segmented({
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final T value;
  final Map<T, String> options;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final entries = options.entries.toList(growable: false);
    final selectedIndex = entries.indexWhere((e) => e.key == value);
    // Magpie `.seg`：按内容宽度紧凑排布，不铺满整行（整行一条大长块不好看）
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: p.surfaceAlt,
          borderRadius: BorderRadius.circular(9),
        ),
        child: _SlidingSegmented(
          labels: [for (final e in entries) e.value],
          selectedIndex: selectedIndex < 0 ? 0 : selectedIndex,
          onSelected: (i) => onChanged(entries[i].key),
          wrap: false,
        ),
      ),
    );
  }
}

/// 可以换行排布的分段/胶囊组，用于正文字体、AI 供应商。
class _SegmentedWrap<T> extends StatelessWidget {
  const _SegmentedWrap({
    required this.options,
    required this.selected,
    required this.labelOf,
    required this.onSelected,
  });

  final List<T> options;
  final T selected;
  final String Function(T) labelOf;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final selectedIndex = options.indexOf(selected);
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: p.surfaceAlt,
          borderRadius: BorderRadius.circular(9),
        ),
        child: _SlidingSegmented(
          labels: [for (final o in options) labelOf(o)],
          selectedIndex: selectedIndex < 0 ? 0 : selectedIndex,
          onSelected: (i) => onSelected(options[i]),
          wrap: true,
        ),
      ),
    );
  }
}

class _Radios<T> extends StatelessWidget {
  const _Radios({
    required this.value,
    required this.options,
    required this.onChanged,
  });
  final T value;
  final Map<T, String> options;
  final ValueChanged<T> onChanged;

  /// 短标签（主题、语言这类）走 Magpie `.seg` 分段控件，长文案仍用列表行。
  bool get _compact =>
      options.length <= 4 &&
      options.values.every((label) => label.runes.length <= 6);

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    if (_compact) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        child: _Segmented<T>(
          value: value,
          options: options,
          onChanged: onChanged,
        ),
      );
    }
    final entries = options.entries.toList(growable: false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < entries.length; i++) ...[
          if (i > 0) const _Hairline(),
          _HoverRow(
            onTap: () => onChanged(entries[i].key),
            selected: value == entries[i].key,
            padding: const EdgeInsets.fromLTRB(14, 11, 12, 11),
            child: Row(
              children: [
                _RadioDot(selected: value == entries[i].key),
                const SizedBox(width: 11),
                Expanded(
                  child: Text(
                    entries[i].value,
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 1.35,
                      color: p.text,
                      fontWeight: value == entries[i].key
                          ? FontWeight.w500
                          : FontWeight.w400,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _AiModelRow extends StatefulWidget {
  const _AiModelRow({
    required this.value,
    required this.providerId,
    required this.baseUrl,
    required this.apiKey,
    required this.hint,
    required this.onSubmitted,
  });

  final String value;
  final String providerId;
  final String baseUrl;
  final String apiKey;
  final String hint;
  final ValueChanged<String> onSubmitted;

  @override
  State<_AiModelRow> createState() => _AiModelRowState();
}

class _AiModelRowState extends State<_AiModelRow> {
  late final _ctrl = TextEditingController(text: widget.value);
  final _focus = FocusNode();
  List<String> _models = const [];
  bool _loading = false;
  String? _error;
  String? _loadedKey;

  String get _sourceKey =>
      '${widget.providerId}|${widget.baseUrl.trim()}|${widget.apiKey.trim()}';

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChange);
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeAutoFetch());
  }

  /// 失焦也保存（系统返回/收键盘不触发 onTapOutside）
  void _onFocusChange() {
    if (!_focus.hasFocus) widget.onSubmitted(_ctrl.text);
  }

  @override
  void didUpdateWidget(covariant _AiModelRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value && widget.value != _ctrl.text) {
      _ctrl.text = widget.value;
    }
    final oldKey =
        '${oldWidget.providerId}|${oldWidget.baseUrl.trim()}|${oldWidget.apiKey.trim()}';
    if (oldKey != _sourceKey) {
      _models = const [];
      _error = null;
      _loadedKey = null;
      WidgetsBinding.instance.addPostFrameCallback((_) => _maybeAutoFetch());
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChange);
    _focus.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  bool get _canAutoFetch {
    final base = widget.baseUrl.trim();
    if (base.isEmpty) return false;
    if (widget.apiKey.trim().isNotEmpty) return true;
    final lower = base.toLowerCase();
    return lower.contains('localhost') || lower.contains('127.0.0.1');
  }

  void _maybeAutoFetch() {
    if (!mounted || _loading) return;
    if (_loadedKey == _sourceKey) return;
    if (!_canAutoFetch) return;
    unawaited(_loadModels(silent: true));
  }

  Future<void> _loadModels({
    bool silent = false,
    bool pickAfter = false,
  }) async {
    if (_loading) return;
    final key = _sourceKey;
    setState(() {
      _loading = true;
      if (!silent) _error = null;
    });
    try {
      final list = await fetchAiModels(
        baseUrl: widget.baseUrl,
        apiKey: widget.apiKey,
        headers: aiExtraHeaders(widget.providerId, widget.baseUrl),
      );
      if (!mounted) return;
      setState(() {
        _models = list;
        _loadedKey = key;
        _error = null;
        _loading = false;
      });
      if (pickAfter) await _pickModel();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e is TranslationException ? e.message : '$e';
        if (!silent) _loadedKey = key;
      });
    }
  }

  Future<void> _pickModel() async {
    if (_models.isEmpty) {
      await _loadModels(pickAfter: true);
      return;
    }
    final picked = await showDialog<String>(
      context: context,
      builder: (_) =>
          _ModelPickerDialog(models: _models, current: _ctrl.text.trim()),
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    setState(() => _ctrl.text = picked);
    widget.onSubmitted(picked);
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '模型',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
              color: p.text,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _ctrl,
                  focusNode: _focus,
                  onSubmitted: widget.onSubmitted,
                  onTapOutside: (_) => widget.onSubmitted(_ctrl.text),
                  style: const TextStyle(fontSize: 13),
                  decoration: InputDecoration(
                    hintText: widget.hint,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 10,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: _models.isEmpty ? '从接口获取模型并选择' : '选择模型',
                onPressed: _loading ? null : _pickModel,
                icon: Icon(Icons.list_alt_rounded, size: 18, color: p.muted),
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints.tightFor(
                  width: 34,
                  height: 34,
                ),
              ),
              IconButton(
                tooltip: '刷新模型列表',
                onPressed: _loading
                    ? null
                    : () => _loadModels(pickAfter: false),
                icon: Icon(Icons.refresh_rounded, size: 18, color: p.muted),
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints.tightFor(
                  width: 34,
                  height: 34,
                ),
              ),
            ],
          ),
          if (_loading)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '正在从接口获取模型列表…',
                style: TextStyle(fontSize: 11.5, color: p.muted),
              ),
            )
          else if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                _error!,
                style: TextStyle(fontSize: 11.5, color: p.accent),
              ),
            )
          else if (_models.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '已从接口获取 ${_models.length} 个模型，点右侧列表按钮选择',
                style: TextStyle(fontSize: 11.5, color: p.muted),
              ),
            ),
        ],
      ),
    );
  }
}

class _ModelPickerDialog extends StatefulWidget {
  const _ModelPickerDialog({required this.models, required this.current});

  final List<String> models;
  final String current;

  @override
  State<_ModelPickerDialog> createState() => _ModelPickerDialogState();
}

class _ModelPickerDialogState extends State<_ModelPickerDialog> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final q = _search.text.trim().toLowerCase();
    final items = q.isEmpty
        ? widget.models
        : widget.models
              .where((m) => m.toLowerCase().contains(q))
              .toList(growable: false);
    return Dialog(
      backgroundColor: p.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540, maxHeight: 560),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 8, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '选择模型（${widget.models.length}）',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: p.text,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(Icons.close_rounded, size: 18, color: p.muted),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                controller: _search,
                autofocus: true,
                onChanged: (_) => setState(() {}),
                style: const TextStyle(fontSize: 13),
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: '搜索模型…',
                  prefixIcon: Icon(Icons.search_rounded, size: 18),
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 10,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Flexible(
              child: items.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(28),
                      child: Text(
                        '没有匹配的模型',
                        style: TextStyle(fontSize: 13, color: p.muted),
                      ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      itemCount: items.length,
                      itemBuilder: (context, i) {
                        final id = items[i];
                        final active = id == widget.current;
                        return InkWell(
                          onTap: () => Navigator.of(context).pop(id),
                          child: AnimatedContainer(
                            duration: Motion.hover,
                            curve: Motion.colorEase,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 18,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: active
                                  ? p.accent.withValues(alpha: 0.08)
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: active
                                    ? p.accent.withValues(alpha: 0.35)
                                    : Colors.transparent,
                              ),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    id,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: active
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                      color: active ? p.accent : p.text,
                                    ),
                                  ),
                                ),
                                if (active)
                                  Icon(
                                    Icons.check_rounded,
                                    size: 16,
                                    color: p.accent,
                                  ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AiProviderChips extends StatelessWidget {
  const _AiProviderChips({required this.selected, required this.onSelected});

  final String selected;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: _SegmentedWrap<String>(
        options: [for (final preset in aiProviders) preset.id],
        selected: selected,
        labelOf: (id) => aiProviders.firstWhere((p) => p.id == id).name,
        onSelected: onSelected,
      ),
    );
  }
}

class _Switch extends StatelessWidget {
  const _Switch({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
    this.enabled = true,
  });

  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final on = enabled ? onChanged : null;
    return _HoverRow(
      onTap: on == null ? null : () => on(!value),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: enabled ? p.text : p.muted,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.45,
                    color: p.muted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 44,
            height: 26,
            child: FittedBox(
              fit: BoxFit.contain,
              child: Switch(
                value: value,
                onChanged: on,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 开机自启动 + 启动最小化。支持 Linux / Windows 桌面。
class _StartupRows extends ConsumerWidget {
  const _StartupRows();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final autoStart = ref.watch(autoStartProvider);
    final startMinimized = ref.watch(startMinimizedProvider);
    final supported = AutoStart.supported;

    Future<void> toggleAutoStart(bool v) async {
      final err = await ref.read(autoStartProvider.notifier).set(v);
      if (!context.mounted) return;
      if (err != null) {
        showNotice(context, err, error: true);
      } else {
        showNotice(
          context,
          v ? '已开启开机自启动' : '已关闭开机自启动',
          duration: const Duration(seconds: 2),
        );
      }
    }

    Future<void> toggleMinimized(bool v) async {
      final err = await ref.read(startMinimizedProvider.notifier).set(v);
      if (!context.mounted) return;
      if (err != null) showNotice(context, err, error: true);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Switch(
          title: '开机自动启动',
          subtitle: supported
              ? '登录系统时自动打开墨读RSS'
              : '当前平台不支持（只有 Linux / Windows 桌面版提供）',
          value: autoStart,
          enabled: supported,
          onChanged: toggleAutoStart,
        ),
        const _Hairline(),
        _Switch(
          title: '启动时最小化到托盘',
          subtitle: '自启动那一次不弹窗口，只在托盘里待着；手动打开照常显示',
          value: startMinimized,
          enabled: supported,
          onChanged: toggleMinimized,
        ),
      ],
    );
  }
}

class _PromptField extends StatefulWidget {
  const _PromptField({
    required this.title,
    required this.value,
    required this.defaultValue,
    required this.helper,
    required this.onSubmitted,
  });

  final String title;
  final String value;
  final String defaultValue;
  final String helper;
  final ValueChanged<String> onSubmitted;

  @override
  State<_PromptField> createState() => _PromptFieldState();
}

class _PromptFieldState extends State<_PromptField> {
  late final _ctrl = TextEditingController(text: widget.value);
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  void _onFocus() {
    if (!_focus.hasFocus) widget.onSubmitted(_ctrl.text);
  }

  @override
  void didUpdateWidget(covariant _PromptField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_focus.hasFocus &&
        widget.value != oldWidget.value &&
        widget.value != _ctrl.text) {
      _ctrl.text = widget.value;
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    _focus.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  widget.title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: p.text,
                  ),
                ),
              ),
              TextButton(
                onPressed: () {
                  _ctrl.text = widget.defaultValue;
                  widget.onSubmitted(widget.defaultValue);
                  setState(() {});
                },
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  foregroundColor: p.muted,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('恢复默认', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          TextField(
            controller: _ctrl,
            focusNode: _focus,
            minLines: 4,
            maxLines: 8,
            onTapOutside: (_) => _focus.unfocus(),
            style: const TextStyle(fontSize: 12.5, height: 1.5),
            decoration: InputDecoration(
              hintText: widget.helper,
              isDense: true,
              contentPadding: const EdgeInsets.all(10),
            ),
          ),
        ],
      ),
    );
  }
}

class _TextField extends StatefulWidget {
  const _TextField({
    required this.label,
    required this.value,
    required this.onSubmitted,
    this.hint,
    this.obscure = false,
  });

  final String label;
  final String value;
  final String? hint;
  final bool obscure;
  final ValueChanged<String> onSubmitted;

  @override
  State<_TextField> createState() => _TextFieldState();
}

class _TextFieldState extends State<_TextField> {
  late final _ctrl = TextEditingController(text: widget.value);
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChange);
  }

  /// 失焦也保存：Android 收起键盘/系统返回不会触发 onTapOutside，
  /// 只靠 onSubmitted 会把用户刚改的值丢掉
  void _onFocusChange() {
    if (!_focus.hasFocus) widget.onSubmitted(_ctrl.text);
  }

  @override
  void didUpdateWidget(covariant _TextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 切换 AI 供应商时把接口地址/模型/Key 同步到输入框
    if (widget.value != oldWidget.value && widget.value != _ctrl.text) {
      _ctrl.text = widget.value;
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChange);
    _focus.dispose();
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
              color: p.text,
            ),
          ),
          const SizedBox(height: 6),
          TextField(
            controller: _ctrl,
            focusNode: _focus,
            obscureText: widget.obscure,
            onSubmitted: widget.onSubmitted,
            onTapOutside: (_) => widget.onSubmitted(_ctrl.text),
            style: const TextStyle(fontSize: 13),
            decoration: InputDecoration(
              hintText: widget.hint,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 11,
                vertical: 10,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
