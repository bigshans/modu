import 'dart:convert';

import 'package:http/http.dart' as http;

import 'ai_providers.dart';
import 'translation.dart';

/// AI 摘要默认 system prompt；支持 {lang} / {target} / {title} 占位符。
const String defaultSummaryPrompt =
    '你是阅读助手。请用{lang}为文章写一份简洁摘要。\n'
    '要求：\n'
    '1. 先用一两句话概括文章主旨；\n'
    '2. 再换行用「• 」列出 3-4 条关键要点，每条一句话；\n'
    '3. 全文控制在 120-220 字；\n'
    '4. 只依据原文，不编造信息；只输出摘要内容，不要寒暄或解释。';

/// 调 OpenAI 兼容接口生成一篇文章的简介。
///
/// 和翻译引擎共用「AI 供应商」配置，但即使翻译选的是 Google，也能单独用 AI
/// 摘要；所以这里不复用 [TranslationService] 的翻译引擎开关。
class AiSummarizer {
  AiSummarizer({
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.headers = const {},
    this.summaryPrompt = '',
    this._client,
  });

  factory AiSummarizer.fromSettings(TranslationSettings s) => AiSummarizer(
    baseUrl: s.openaiBase,
    apiKey: s.openaiKey,
    model: s.openaiModel,
    headers: aiExtraHeaders(s.aiProvider, s.openaiBase),
    summaryPrompt: s.summaryPrompt,
  );

  final String baseUrl;
  final String apiKey;
  final String model;
  final Map<String, String> headers;

  /// 用户自定义的摘要 prompt；空字符串用 [defaultSummaryPrompt]。
  final String summaryPrompt;
  final http.Client? _client;

  Future<String> summarize({
    required String title,
    required String body,
    required String targetLang,
  }) async {
    final base = baseUrl.trim();
    final m = model.trim();
    if (base.isEmpty) {
      throw TranslationException(
        '还没有配置 AI 供应商：请到 设置 → AI 供应商 填写接口地址',
      );
    }
    if (m.isEmpty) {
      throw TranslationException(
        '还没有填写 AI 模型：请到 设置 → AI 供应商 选择模型',
      );
    }

    final langName = _langName(targetLang);
    final template =
        summaryPrompt.trim().isEmpty ? defaultSummaryPrompt : summaryPrompt;
    final system = template
        .replaceAll('{lang}', langName)
        .replaceAll('{target}', langName)
        .replaceAll('{title}', title.trim());
    final user = '标题：${title.trim()}\n\n正文：\n$body';

    final engine = OpenAiCompatEngine(
      baseUrl: base,
      apiKey: apiKey,
      model: m,
      headers: headers,
      client: _client,
    );
    final out = await engine.complete(
      system: system,
      user: user,
      temperature: 0.3,
    );
    if (out.trim().isEmpty) throw TranslationException('AI 摘要返回空结果');
    return out.trim();
  }

  static String _langName(String code) => switch (code) {
    'zh-CN' || 'zh' => '简体中文',
    'zh-TW' => '繁体中文',
    'en' => '英语',
    'ja' => '日语',
    'ko' => '韩语',
    _ => code,
  };
}


/// AI 一次给出的两类分类建议：
/// - [select]：从已有文件夹里选一个；
/// - [newFolder]：建议新建一个分类名。
class FolderSuggestions {
  const FolderSuggestions({this.select, this.newFolder});

  final String? select;
  final String? newFolder;

  bool get isEmpty => select == null && newFolder == null;
}

/// AI 给新订阅建议分类（已有可选 + 可新建）。
///
/// 结果只是「建议」，最终仍由用户点击「选择」/「新增」才生效。
class AiFolderSuggester {
  AiFolderSuggester({
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.headers = const {},
    this._client,
  });

  factory AiFolderSuggester.fromSettings(TranslationSettings s) =>
      AiFolderSuggester(
        baseUrl: s.openaiBase,
        apiKey: s.openaiKey,
        model: s.openaiModel,
        headers: aiExtraHeaders(s.aiProvider, s.openaiBase),
      );

  final String baseUrl;
  final String apiKey;
  final String model;
  final Map<String, String> headers;
  final http.Client? _client;

  bool get configured => baseUrl.trim().isNotEmpty && model.trim().isNotEmpty;

  Future<FolderSuggestions?> suggestFolders({
    required String title,
    String? siteUrl,
    String feedUrl = '',
    List<String> articleTitles = const [],
    required List<String> folders,
  }) async {
    final list = [
      for (final f in folders)
        if (f.trim().isNotEmpty) f.trim(),
    ];
    if (!configured) return null;

    const system = '你是 RSS 订阅分类助手。根据订阅信息同时给出两类建议：\n'
        '1. SELECT：从候选文件夹里选一个最合适的；没有合适的写 NONE；\n'
        '2. NEW：建议一个新的简短分类名（2-6 个字），即使有合适的旧文件夹也可以给一个更贴切的。\n'
        '严格输出两行，不要解释：\n'
        'SELECT: 文件夹名或 NONE\n'
        'NEW: 新分类名或 NONE';
    final user = StringBuffer()
      ..writeln('候选文件夹：')
      ..writeln(list.isEmpty ? '（暂无）' : list.map((f) => '- $f').join('\n'))
      ..writeln()
      ..writeln('订阅标题：${title.trim()}')
      ..writeln('站点：${(siteUrl ?? '').trim()}')
      ..writeln('订阅地址：${feedUrl.trim()}');
    if (articleTitles.isNotEmpty) {
      user.writeln('最近文章：');
      for (final t in articleTitles.take(5)) {
        final s = t.trim();
        if (s.isNotEmpty) user.writeln('- $s');
      }
    }

    final engine = OpenAiCompatEngine(
      baseUrl: baseUrl.trim(),
      apiKey: apiKey,
      model: model.trim(),
      headers: headers,
      client: _client,
    );
    final out = await engine
        .complete(system: system, user: user.toString(), temperature: 0)
        .timeout(const Duration(seconds: 15));
    return parseSuggestions(out, list);
  }

  /// 解析模型回复里的「选择已有」和「新建」两类建议。
  static FolderSuggestions? parseSuggestions(String raw, List<String> folders) {
    String? selectRaw;
    String? newRaw;

    // 兼容模型直接回 JSON：{"select": "...", "new": "..."}
    final jsonMatch = RegExp(r'\{[\s\S]*\}').firstMatch(raw);
    if (jsonMatch != null) {
      try {
        final obj = jsonDecode(jsonMatch.group(0)!) as Map<String, dynamic>;
        selectRaw = (obj['select'] ?? obj['existing'] ?? obj['choose'] ?? obj['folder'])
            ?.toString()
            .trim();
        newRaw = (obj['new'] ?? obj['new_folder'] ?? obj['create'] ?? obj['newFolder'])
            ?.toString()
            .trim();
      } catch (_) {}
    }

    if (selectRaw == null && newRaw == null) {
      final sel = RegExp(
        r'(?:SELECT|选择|已有(?:分类)?)\s*[:：]\s*([^\n\r]+)',
        caseSensitive: false,
      ).firstMatch(raw);
      final nw = RegExp(
        r'(?:NEW|新增|新建(?:分类)?|新分类)\s*[:：]\s*([^\n\r]+)',
        caseSensitive: false,
      ).firstMatch(raw);
      selectRaw = sel?.group(1)?.trim();
      newRaw = nw?.group(1)?.trim();
    }

    // 模型没按格式、只回了一个词：能对上已有文件夹就当选已有，否则当新分类
    if (selectRaw == null && newRaw == null) {
      final single = _cleanName(raw);
      if (single != null) {
        final existing = _pickExisting(single, folders);
        if (existing != null) {
          selectRaw = existing;
        } else {
          newRaw = single;
        }
      }
    }

    selectRaw = _stripPrefix(selectRaw);
    newRaw = _stripPrefix(newRaw);
    final select = _pickExisting(selectRaw, folders);
    var newFolder = _cleanName(newRaw ?? '');
    if (newFolder != null && folders.contains(newFolder)) {
      // 和已有文件夹重名就不算「新建」
      newFolder = null;
    }
    if (select == null && newFolder == null) return null;
    return FolderSuggestions(select: select, newFolder: newFolder);
  }

  static String? _stripPrefix(String? raw) {
    if (raw == null) return null;
    final s = raw.replaceFirst(
      RegExp(r'^(?:SELECT|NEW|选择|新建|新增|新分类|已有(?:分类)?)\s*[:：]\s*',
          caseSensitive: false),
      '',
    );
    return s.trim();
  }

  static String? _pickExisting(String? raw, List<String> folders) {
    final text = _cleanName(raw ?? '');
    if (text == null) return null;
    for (final f in folders) {
      if (text == f) return f;
    }
    final hits = [
      for (final f in folders)
        if (f.isNotEmpty && text.contains(f)) f,
    ]..sort((a, b) => b.length.compareTo(a.length));
    return hits.isEmpty ? null : hits.first;
  }

  static String? _cleanName(String raw) {
    var text = raw.trim();
    text = text.replaceAll(RegExp(r'''^[\s"'\u0060“”‘’「」【】\[\]()（）:：]+'''), '');
    text = text.replaceAll(RegExp(r'''[\s"'\u0060“”‘’「」【】\[\]()（）。.!！?？,，]+$'''), '');
    text = text.trim();
    if (text.isEmpty) return null;
    final lower = text.toLowerCase();
    const none = {'none', 'null', 'n/a', '无', '未分类', '不分类', '没有', '无匹配', '无法判断'};
    if (none.contains(lower)) return null;
    if (text.length > 12) return null;
    if (text.contains('\n') || text.contains('\r')) return null;
    if (RegExp(r'[,，。.!！?？:：;；、]').hasMatch(text)) return null;
    if (!RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(text)) return null;
    return text;
  }
}
