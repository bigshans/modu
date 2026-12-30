import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../data/math_markup.dart';
import '../data/models.dart';
import 'net.dart';

/// 引擎只负责「把一段文本翻成另一种语言」，批量、缓存、并发、断点续译都在
/// [TranslationService] 里统一处理，换引擎不影响这些逻辑。
abstract class TranslationEngine {
  String get id;
  String get name;

  /// 可以包含多个由 \n\n 分隔的段落，实现必须保留这个分隔
  Future<String> translate(String text, {required String target, String? source});
}

class TranslationException implements Exception {
  TranslationException(this.message, {this.retryable = false});
  final String message;
  final bool retryable;
  @override
  String toString() => message;
}

class RateLimitedException extends TranslationException {
  RateLimitedException() : super('请求过于频繁，稍后再试', retryable: true);
}

/// Google 免费端点（translate_a/single）。不需要 key，够快；
/// 官方 Cloud Translation 也兼容这个引擎的语义，将来换成带 key 的版本只需替换 URL 与鉴权。
class GoogleEngine implements TranslationEngine {
  GoogleEngine({http.Client? client}) : _injected = client;

  final http.Client? _injected;


  @override
  String get id => 'google';

  @override
  String get name => 'Google 翻译';

  @override
  Future<String> translate(String text, {required String target, String? source}) async {
    if (text.trim().isEmpty) return text;

    final uri = Uri.https('translate.googleapis.com', '/translate_a/single', {
      'client': 'gtx',
      'sl': source ?? 'auto',
      'tl': target,
      'dt': 't',
      'q': text,
    });

    final res = _injected != null
        ? await _injected.get(uri, headers: {'User-Agent': kUserAgent})
            .timeout(const Duration(seconds: 20))
        : await Net.withFallback(
            (c) => c
                .get(uri, headers: {'User-Agent': kUserAgent})
                .timeout(const Duration(seconds: 20)),
            uri: uri,
          );

    if (res.statusCode == 429) throw RateLimitedException();
    if (res.statusCode != 200) {
      throw TranslationException('Google 返回 ${res.statusCode}', retryable: res.statusCode >= 500);
    }

    final dynamic body = jsonDecode(utf8.decode(res.bodyBytes));
    if (body is! List || body.isEmpty || body.first is! List) {
      throw TranslationException('Google 返回了无法解析的结果');
    }
    final buf = StringBuffer();
    for (final seg in body.first as List) {
      if (seg is List && seg.isNotEmpty && seg.first is String) {
        buf.write(seg.first as String);
      }
    }
    final out = buf.toString();
    if (out.isEmpty) throw TranslationException('翻译结果为空');
    return out;
  }

}

/// MyMemory 免费翻译接口：免 key，匿名有每日额度，长段落自动按句切片。
class MyMemoryEngine implements TranslationEngine {
  MyMemoryEngine({http.Client? client}) : _injected = client;

  final http.Client? _injected;

  @override
  String get id => 'mymemory';

  @override
  String get name => 'MyMemory（免费）';

  static const _maxChunk = 450;

  @override
  Future<String> translate(
    String text, {
    required String target,
    String? source,
  }) async {
    if (text.trim().isEmpty) return text;
    final paragraphs = text.split(RegExp(r'\n\s*\n'));
    final out = <String>[];
    for (final p in paragraphs) {
      if (p.trim().isEmpty) {
        out.add(p);
        continue;
      }
      out.add(await _translateParagraph(p.trim(), target: target, source: source));
    }
    return out.join('\n\n');
  }

  Future<String> _translateParagraph(
    String text, {
    required String target,
    String? source,
  }) async {
    final chunks = _split(text, _maxChunk);
    final translated = <String>[];
    for (final chunk in chunks) {
      translated.add(await _translateChunk(chunk, target: target, source: source));
    }
    return translated.join('');
  }

  static List<String> _split(String text, int max) {
    if (text.length <= max) return [text];
    final sentences = text.split(RegExp(r'(?<=[.!?。！？])\s*'));
    final chunks = <String>[];
    final buf = StringBuffer();
    for (final s in sentences) {
      if (s.isEmpty) continue;
      if (buf.isNotEmpty && buf.length + s.length > max) {
        chunks.add(buf.toString());
        buf.clear();
      }
      if (s.length > max) {
        if (buf.isNotEmpty) {
          chunks.add(buf.toString());
          buf.clear();
        }
        for (var i = 0; i < s.length; i += max) {
          chunks.add(s.substring(i, i + max > s.length ? s.length : i + max));
        }
      } else {
        buf.write(s);
      }
    }
    if (buf.isNotEmpty) chunks.add(buf.toString());
    return chunks;
  }

  Future<String> _translateChunk(
    String text, {
    required String target,
    String? source,
  }) async {
    final pair = '${_mapLang(source ?? 'auto')}|${_mapLang(target)}';
    final uri = Uri.https('api.mymemory.translated.net', '/get', {
      'q': text,
      'langpair': pair,
    });
    final res = _injected != null
        ? await _injected.get(uri, headers: {'User-Agent': kUserAgent})
            .timeout(const Duration(seconds: 30))
        : await Net.withFallback(
            (c) => c
                .get(uri, headers: {'User-Agent': kUserAgent})
                .timeout(const Duration(seconds: 30)),
            uri: uri,
          );
    if (res.statusCode == 429) throw RateLimitedException();
    if (res.statusCode != 200) {
      throw TranslationException('MyMemory 返回 ${res.statusCode}');
    }
    final map = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    final status = int.tryParse('${map['responseStatus'] ?? 200}') ?? 200;
    if (map['quotaFinished'] == true) {
      throw TranslationException('MyMemory 今天的免费额度用完了，明天再试或换引擎');
    }
    if (status != 200) {
      final detail = '${map['responseDetails'] ?? ''}'.trim();
      throw TranslationException(
        detail.isEmpty ? 'MyMemory 返回 $status' : 'MyMemory：$detail',
        retryable: status >= 500,
      );
    }
    final data = map['responseData'];
    final out = data is Map ? data['translatedText'] : null;
    if (out is! String || out.trim().isEmpty) {
      throw TranslationException('MyMemory 返回空结果');
    }
    final trimmed = out.trim();
    if (trimmed.toUpperCase().contains('MYMEMORY WARNING')) {
      throw TranslationException('MyMemory 免费额度用完了，明天再试或换引擎');
    }
    return trimmed;
  }

  static String _mapLang(String code) {
    final c = code.toLowerCase();
    if (c == 'auto') return 'Autodetect';
    if (c == 'zh-cn' || c == 'zh') return 'zh-CN';
    if (c == 'zh-tw') return 'zh-TW';
    if (c == 'ja') return 'ja-JP';
    if (c == 'ko') return 'ko-KR';
    if (c == 'en') return 'en-GB';
    return code;
  }
}

/// LibreTranslate：开源翻译服务，可自建，也可填官方 portal 申请的 Key。
class LibreTranslateEngine implements TranslationEngine {
  LibreTranslateEngine({
    required this.baseUrl,
    required this.apiKey,
    http.Client? client,
  }) : _injected = client;

  final String baseUrl;
  final String apiKey;
  final http.Client? _injected;

  @override
  String get id => 'libretranslate';

  @override
  String get name => 'LibreTranslate';

  @override
  Future<String> translate(
    String text, {
    required String target,
    String? source,
  }) async {
    if (text.trim().isEmpty) return text;
    final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) {
      throw TranslationException(
        '还没有配置 LibreTranslate 地址：自建实例填地址，或用官方 portal 的 Key',
      );
    }
    final url = base.endsWith('/translate') ? base : '$base/translate';
    final uri = Uri.parse(url);
    final body = jsonEncode({
      'q': text,
      'source': _mapLang(source ?? 'auto'),
      'target': _mapLang(target),
      'format': 'text',
      if (apiKey.trim().isNotEmpty) 'api_key': apiKey.trim(),
    });
    final res = _injected != null
        ? await _injected
            .post(
              uri,
              headers: {'Content-Type': 'application/json'},
              body: body,
            )
            .timeout(const Duration(seconds: 30))
        : await Net.withFallback(
            (c) => c
                .post(
                  uri,
                  headers: {'Content-Type': 'application/json'},
                  body: body,
                )
                .timeout(const Duration(seconds: 30)),
            uri: uri,
          );
    if (res.statusCode == 429) throw RateLimitedException();
    if (res.statusCode != 200) {
      final raw = utf8.decode(res.bodyBytes, allowMalformed: true);
      String detail = raw;
      try {
        final map = jsonDecode(raw);
        if (map is Map && map['error'] is String) detail = map['error'] as String;
      } catch (_) {}
      if (detail.length > 160) detail = '${detail.substring(0, 160)}…';
      throw TranslationException(
        'LibreTranslate 返回 ${res.statusCode}: $detail',
        retryable: res.statusCode >= 500,
      );
    }
    final map = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    final out = map['translatedText'];
    if (out is! String || out.trim().isEmpty) {
      throw TranslationException('LibreTranslate 返回空结果');
    }
    return out.trim();
  }

  static String _mapLang(String code) {
    final c = code.toLowerCase();
    if (c == 'auto') return 'auto';
    if (c == 'zh-cn' || c == 'zh') return 'zh';
    if (c == 'zh-tw') return 'zt';
    if (c == 'ja') return 'ja';
    if (c == 'ko') return 'ko';
    if (c == 'en') return 'en';
    return code;
  }
}

/// LLM 翻译默认 system prompt；用户可在设置页改成自己的版本，支持 {lang} 占位符。
const String defaultTranslatePrompt =
    '你是专业翻译引擎。把用户提供的文本翻译成{lang}。'
    '只输出译文，不要解释、不要加引号。'
    '保留原文的段落分隔（\\n\\n）与行内标记（如 **粗体**、[链接](url)、`代码`）。'
    '数学公式原样保留：`\$...\$`、`\$\$...\$\$`、`\\(...\\)`、`\\[...\\]` 里的内容不要翻译，'
    '不要改反斜杠和命令名。'
    '占位标记形如 [[0]]、[[M0]]、[[F0]]，必须原样保留，不要改写或删除，标记后面的文字照常翻译。'
    '专有名词、产品名、代码标识符保持原样。';

/// OpenAI 兼容接口（DeepSeek / Ollama / 各类中转都认）。
/// 质量比 MT 好，尤其是长句和术语，代价是需要 key 或本地模型。
class OpenAiCompatEngine implements TranslationEngine {
  OpenAiCompatEngine({
    required this.baseUrl,
    required this.apiKey,
    required this.model,
    this.headers = const {},
    this.translatePrompt = '',
    http.Client? client,
  }) : _injected = client;

  final String baseUrl;
  final String apiKey;
  final String model;

  /// 供应商要求的额外请求头（例如 OpenCode Go 的会话头）
  final Map<String, String> headers;

  /// 用户自定义的翻译 prompt；空字符串用 [defaultTranslatePrompt]。
  final String translatePrompt;
  final http.Client? _injected;


  @override
  String get id => 'openai';

  @override
  String get name => 'LLM 翻译（$model）';

  /// 通用 chat/completions 调用：翻译和 AI 摘要共用，不绑定单一提示词。
  Future<String> complete({
    required String system,
    required String user,
    double temperature = 0.2,
  }) async {
    final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) throw TranslationException('AI 接口地址为空');
    final url = base.endsWith('/chat/completions')
        ? base
        : '$base/chat/completions';

    final uri = Uri.parse(url);
    final requestHeaders = {
      'Content-Type': 'application/json',
      ...headers,
      if (apiKey.trim().isNotEmpty)
        'Authorization': 'Bearer ${apiKey.trim()}',
    };
    final payload = jsonEncode({
      'model': model.trim(),
      'temperature': temperature,
      'stream': false,
      'messages': [
        {'role': 'system', 'content': system},
        {'role': 'user', 'content': user},
      ],
    });
    final res = _injected != null
        ? await _injected
            .post(uri, headers: requestHeaders, body: payload)
            .timeout(const Duration(seconds: 90))
        : await Net.withFallback(
            (c) => c
                .post(uri, headers: requestHeaders, body: payload)
                .timeout(const Duration(seconds: 90)),
            uri: uri,
          );

    if (res.statusCode == 429) throw RateLimitedException();
    if (res.statusCode != 200) {
      final raw = utf8.decode(res.bodyBytes, allowMalformed: true);
      String detail = raw;
      try {
        final map = jsonDecode(raw);
        final msg = (map['error'] is Map ? map['error']['message'] : null) ??
            (map['message'] ?? map['error']);
        if (msg is String && msg.trim().isNotEmpty) detail = msg.trim();
      } catch (_) {}
      if (detail.length > 180) detail = '${detail.substring(0, 180)}…';
      final hint = (res.statusCode == 401 || res.statusCode == 403)
          ? '（请检查 API Key）'
          : '';
      throw TranslationException(
        'AI 返回 ${res.statusCode}$hint: $detail',
        retryable: res.statusCode >= 500,
      );
    }
    final map = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    final content =
        (map['choices'] as List?)?.firstOrNull?['message']?['content']
            as String?;
    if (content == null || content.trim().isEmpty) {
      throw TranslationException('AI 返回空结果');
    }
    return content.trim();
  }

  @override
  Future<String> translate(String text, {required String target, String? source}) async {
    if (text.trim().isEmpty) return text;
    final langName = _langName(target);
    final template =
        translatePrompt.trim().isEmpty ? defaultTranslatePrompt : translatePrompt;
    final system = template
        .replaceAll('{lang}', langName)
        .replaceAll('{target}', langName);
    return complete(
      system: system,
      user: text,
      temperature: 0.2,
    );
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

class TranslationSettings {
  const TranslationSettings({
    this.engine = 'google',
    this.aiProvider = 'openai',
    this.targetLang = 'zh-CN',
    this.bilingual = false,
    this.translationStyle = 'plain',
    this.autoTranslate = false,
    this.autoSummary = false,
    this.aiFolderSuggest = true,
    this.aiDigestAuto = false,
    this.aiDigestBatchSize = 20,
    this.aiDigestFocus = '',
    this.aiDigestPrompt = '',
    this.summaryMinChars = 200,
    this.adBlock = true,
    this.translatePrompt = '',
    this.summaryPrompt = '',
    this.libreBase = 'https://libretranslate.com',
    this.libreKey = '',
    this.openaiBase = 'https://api.openai.com/v1',
    this.openaiKey = '',
    this.openaiModel = 'gpt-4o-mini',
  });

  final String engine;
  final String aiProvider;
  final String targetLang;
  final bool bilingual;

  /// 双语对照时译文块的样子：quote（左竖线+淡底）/ card（卡片）/ plain（普通段落）
  final String translationStyle;
  final bool autoTranslate;
  final bool autoSummary;

  /// 添加新订阅且没选文件夹时，让 AI 建议一个已有文件夹（只建议，用户确认才改）
  final bool aiFolderSuggest;

  /// 打开应用时如果今天有新文章且还没生成日报，就自动生成
  final bool aiDigestAuto;

  /// AI 日报每批压缩多少篇文章（5~50，默认 20）
  final int aiDigestBatchSize;

  /// AI 日报的关注偏好（比如「优先 AI、Linux，跳过促销」）
  final String aiDigestFocus;

  /// 自定义 AI 日报汇总 prompt；空字符串表示使用默认 prompt
  final String aiDigestPrompt;
  final int summaryMinChars;
  final bool adBlock;

  /// 用户自定义 prompt；空字符串表示使用默认 prompt。
  final String translatePrompt;
  final String summaryPrompt;

  /// LibreTranslate 的实例地址与 API Key（自建实例可留空 Key）
  final String libreBase;
  final String libreKey;
  final String openaiBase;
  final String openaiKey;
  final String openaiModel;

  TranslationSettings copyWith({
    String? engine,
    String? aiProvider,
    String? targetLang,
    bool? bilingual,
    String? translationStyle,
    bool? autoTranslate,
    bool? autoSummary,
    bool? aiFolderSuggest,
    bool? aiDigestAuto,
    int? aiDigestBatchSize,
    String? aiDigestFocus,
    String? aiDigestPrompt,
    int? summaryMinChars,
    bool? adBlock,
    String? translatePrompt,
    String? summaryPrompt,
    String? libreBase,
    String? libreKey,
    String? openaiBase,
    String? openaiKey,
    String? openaiModel,
  }) => TranslationSettings(
    engine: engine ?? this.engine,
    aiProvider: aiProvider ?? this.aiProvider,
    targetLang: targetLang ?? this.targetLang,
    bilingual: bilingual ?? this.bilingual,
    translationStyle: translationStyle ?? this.translationStyle,
    autoTranslate: autoTranslate ?? this.autoTranslate,
    autoSummary: autoSummary ?? this.autoSummary,
    aiFolderSuggest: aiFolderSuggest ?? this.aiFolderSuggest,
    aiDigestAuto: aiDigestAuto ?? this.aiDigestAuto,
    aiDigestBatchSize: aiDigestBatchSize ?? this.aiDigestBatchSize,
    aiDigestFocus: aiDigestFocus ?? this.aiDigestFocus,
    aiDigestPrompt: aiDigestPrompt ?? this.aiDigestPrompt,
    summaryMinChars: summaryMinChars ?? this.summaryMinChars,
    adBlock: adBlock ?? this.adBlock,
    translatePrompt: translatePrompt ?? this.translatePrompt,
    summaryPrompt: summaryPrompt ?? this.summaryPrompt,
    libreBase: libreBase ?? this.libreBase,
    libreKey: libreKey ?? this.libreKey,
    openaiBase: openaiBase ?? this.openaiBase,
    openaiKey: openaiKey ?? this.openaiKey,
    openaiModel: openaiModel ?? this.openaiModel,
  );
}

/// 一条订阅 + 全局设置，翻译到底该怎么办。
///
/// 三种情况必须分开看：
/// - 订阅明确关掉了翻译（off）：怎么都不翻，全局开了也不翻；
/// - 订阅明确指定了模式（translated / bilingual）：按订阅的来，不看全局开关；
/// - 订阅跟随全局（auto，或从没设置过）：翻不翻、显示成什么都听全局的。
class TranslationPolicy {
  const TranslationPolicy({
    required this.enabled,
    required this.lang,
    required this.displayMode,
  });

  const TranslationPolicy.off()
      : enabled = false,
        lang = '',
        displayMode = 'translated';

  /// 要不要自动翻译
  final bool enabled;

  /// 目标语言：订阅单独指定过就用它，否则用全局的
  final String lang;

  /// 翻完列表/阅读页显示成什么：translated / bilingual
  final String displayMode;
}

TranslationPolicy resolveTranslationPolicy({
  required String? feedMode,
  required String? feedLang,
  required TranslationSettings settings,
}) {
  if (feedMode == 'off') return const TranslationPolicy.off();

  final explicit = switch (feedMode) {
    'bilingual' => 'bilingual',
    'translated' => 'translated',
    _ => null, // auto / 没设置 = 跟随全局
  };

  return TranslationPolicy(
    enabled: explicit != null || settings.autoTranslate,
    lang: (feedLang != null && feedLang.isNotEmpty) ? feedLang : settings.targetLang,
    displayMode: explicit ?? (settings.bilingual ? 'bilingual' : 'translated'),
  );
}

/// 翻译过程对外暴露的状态
class TranslationProgress {
  const TranslationProgress({this.done = 0, this.total = 0, this.error});
  final int done;
  final int total;
  final String? error;
  bool get isRunning => total > 0 && done < total && error == null;
  double get fraction => total == 0 ? 0 : done / total;
}

class TranslationService {
  TranslationService({TranslationEngine? engine}) : engine = engine ?? GoogleEngine();

  /// 引擎由设置页装配，这里只保留一个可替换的引用
  TranslationEngine engine;

  /// 单块翻译（供「重译这一段」用）
  Future<String> translateOne(String text, {required String target}) async {
    final p = protectMath(text);
    final out = await _withRetry(() => engine.translate(p.text, target: target));
    return restoreMath(out, p.tokens);
  }

  /// 把 blocks 里需要翻译的段落翻成 target，逐块回填。
  /// - 已经有缓存的直接跳过（除非 force）
  /// - 一次请求带多个段落，用 \n\n 分隔；返回后若切分数量对不上，退回逐段请求
  /// - 目标语言与原文语言一致时直接跳过，不做无意义的往返
  Future<Map<int, String>> translateBlocks({
    required int articleId,
    required List<Block> blocks,
    required String target,
    required Future<Map<int, String>> Function() loadCache,
    required Future<void> Function(int index, String srcHash, String text) saveCache,
    bool force = false,
    void Function(int done, int total)? onProgress,
    void Function(int index, String text)? onBlock,
    bool Function()? isCancelled,
  }) async {
    // force = 用户主动要求重译，语言判定也一并跳过
    final cache = force ? <int, String>{} : await loadCache();
    final result = <int, String>{};

    final pending = <int>[];
    for (var i = 0; i < blocks.length; i++) {
      final b = blocks[i];
      if (!b.translatable) continue;
      if (!force && _sameLanguage(b.text, target)) continue;
      if (cache.containsKey(i)) {
        result[i] = cache[i]!;
        onBlock?.call(i, cache[i]!);
        continue;
      }
      pending.add(i);
    }

    final total = pending.length;
    var done = 0;
    onProgress?.call(done, total);
    if (total == 0) return result;

    // 译文按段落下标从小到大吐出去。
    // 三个并发的 worker 谁先回来不一定，不排队的话就会出现「下面几段先出译文、
    // 上面的还在转」——读起来就是翻译从下往上长。
    final arrived = <int, String>{};
    var emitPos = 0;
    void advance() {
      while (emitPos < pending.length && arrived.containsKey(pending[emitPos])) {
        final i = pending[emitPos++];
        final text = arrived.remove(i)!;
        if (text.isNotEmpty) onBlock?.call(i, text);
      }
    }

    void deliver(int i, String text) {
      arrived[i] = text;
      advance();
    }

    // 失败/空结果的段也要占位，否否则后面的段会卡在缓冲里出不去
    void drop(int i) => deliver(i, '');

    // 公式换成占位符，翻译引擎碰不到 TeX；回填时再换回来
    final protected = <int, ProtectedMath>{
      for (final i in pending) i: protectMath(blocks[i].text.trim()),
    };

    // 相邻块打包，控制单次请求体积
    final chunks = <List<int>>[];
    var cur = <int>[];
    var curLen = 0;
    for (final i in pending) {
      final len = protected[i]!.text.length;
      if (cur.isNotEmpty && (curLen + len > 1600 || cur.length >= 6)) {
        chunks.add(cur);
        cur = <int>[];
        curLen = 0;
      }
      cur.add(i);
      curLen += len + 2;
    }
    if (cur.isNotEmpty) chunks.add(cur);

    var next = 0;
    Future<void> worker() async {
      while (true) {
        if (isCancelled?.call() ?? false) return;
        final idx = next++;
        if (idx >= chunks.length) return;
        final chunk = chunks[idx];

        final texts = chunk.map((i) => protected[i]!.text).toList();
        final joined = texts.join('\n\n');

        List<String>? parts;
        try {
          final out = await _withRetry(() => engine.translate(joined, target: target));
          parts = out.split(RegExp(r'\n\s*\n'));
          if (parts.length != chunk.length) parts = null;
        } on RateLimitedException {
          parts = null;
        } on TranslationException {
          parts = null;
        }

        if (parts == null) {
          // 退化成逐段
          for (final i in chunk) {
            if (isCancelled?.call() ?? false) return;
            try {
              final out = restoreMath(
                await _withRetry(
                  () => engine.translate(protected[i]!.text, target: target),
                ),
                protected[i]!.tokens,
              );
              result[i] = out;
              await saveCache(i, _hash(blocks[i].text), out);
              deliver(i, out);
            } on TranslationException {
              // 单段失败就跳过，不让整篇崩
              drop(i);
            }
            done++;
            onProgress?.call(done, total);
            await Future<void>.delayed(const Duration(milliseconds: 120));
          }
          continue;
        }

        for (var k = 0; k < chunk.length; k++) {
          final i = chunk[k];
          final raw = parts[k].trim();
          if (raw.isEmpty) {
            drop(i);
            continue;
          }
          final out = restoreMath(raw, protected[i]!.tokens);
          result[i] = out;
          await saveCache(i, _hash(blocks[i].text), out);
          deliver(i, out);
        }
        done += chunk.length;
        onProgress?.call(done, total);
        await Future<void>.delayed(const Duration(milliseconds: 80));
      }
    }

    await Future.wait(List.generate(3, (_) => worker()));
    advance();
    return result;
  }

  /// 给网页翻译用：一堆互不相关的独立段落 → 译文，边翻边回调。
  ///
  /// 跟 [translateBlocks] 的区别是它不碰文章、不落库缓存，只负责：
  /// - 跳过已经是目标语言的段落（否则中文页面会被「译」成中文）
  /// - 相同文本只翻一次（网页里导航、版权、重复标题很多）
  /// - 相邻段落打包成一次请求，数量对不上就退化成逐段
  /// - 并发 3，失败不拖垮整页
  /// - 译文按**传入顺序**回调（`onSegment`），并发再快也不会乱序上位
  Future<Map<int, String>> translateSegments(
    List<String> texts, {
    required String target,
    void Function(int index, String text)? onSegment,
    void Function(int index, Object error)? onFailed,
    void Function(int done, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final result = <int, String>{};
    final groups = <String, List<int>>{};
    final protected = <String, ProtectedMath>{};
    for (var i = 0; i < texts.length; i++) {
      final t = texts[i].trim();
      if (t.isEmpty) continue;
      if (_sameLanguage(t, target)) continue;
      groups.putIfAbsent(t, () => []).add(i);
      protected[t] ??= protectMath(t);
    }

    final total = groups.values.fold<int>(0, (a, b) => a + b.length);
    var done = 0;
    onProgress?.call(0, total);
    if (total == 0) return result;

    // 按原文顺序排队吐结果：几路并发谁先回来不一定，不排队的话
    // 译文就会从页面中间/底部往上冒
    final order = [
      for (var i = 0; i < texts.length; i++)
        if (groups.containsKey(texts[i].trim())) i,
    ];
    final arrived = <int, String>{};
    var emitPos = 0;
    void advance() {
      while (emitPos < order.length && arrived.containsKey(order[emitPos])) {
        final i = order[emitPos++];
        final text = arrived.remove(i)!;
        if (text.isNotEmpty) onSegment?.call(i, text);
      }
    }

    final keys = groups.keys.toList();
    final chunks = <List<String>>[];
    var cur = <String>[];
    var curLen = 0;
    for (final k in keys) {
      final len = protected[k]!.text.length;
      if (cur.isNotEmpty && (curLen + len > 1600 || cur.length >= 6)) {
        chunks.add(cur);
        cur = <String>[];
        curLen = 0;
      }
      cur.add(k);
      curLen += len + 2;
    }
    if (cur.isNotEmpty) chunks.add(cur);

    void tick(int n) {
      done += n;
      onProgress?.call(done, total);
    }

    void emit(String key, String out) {
      final indices = groups[key]!;
      for (final i in indices) {
        result[i] = out;
        arrived[i] = out;
        advance();
      }
      tick(indices.length);
    }

    /// 失败/空结果的段也占位，否则后面的段会卡在缓冲里出不去；
    /// 同时把失败原因回调给调用方，方便网页翻译重试这些段落。
    void drop(List<String> keys, Object? error) {
      for (final key in keys) {
        for (final i in groups[key]!) {
          arrived[i] = '';
          if (error != null) onFailed?.call(i, error);
          advance();
        }
      }
    }

    var rateLimited = false;
    var next = 0;
    Future<void> worker() async {
      while (true) {
        if (rateLimited || (isCancelled?.call() ?? false)) return;
        final at = next++;
        if (at >= chunks.length) return;
        final chunk = chunks[at];

        final sent = chunk.map((k) => protected[k]!.text).toList();
        List<String>? parts;
        Object? chunkError;
        try {
          final out = await _withRetry(() => engine.translate(sent.join('\n\n'), target: target));
          parts = out.split(RegExp(r'\n\s*\n'));
          if (parts.length != chunk.length) parts = null;
        } on RateLimitedException catch (e) {
          rateLimited = true;
          chunkError = e;
        } on TranslationException catch (e) {
          chunkError = e;
        }

        if (chunkError is RateLimitedException) {
          // 被限流就整批停下：其余段落标失败，交给上层退避重试
          for (final key in chunk) {
            drop([key], chunkError);
            tick(1);
          }
          return;
        }

        if (parts != null) {
          for (var k = 0; k < chunk.length; k++) {
            final key = chunk[k];
            final raw = parts[k].trim();
            if (raw.isEmpty) {
              drop([key], TranslationException('翻译结果为空'));
              tick(1);
            } else {
              emit(key, restoreMath(raw, protected[key]!.tokens));
            }
          }
          await Future<void>.delayed(const Duration(milliseconds: 80));
          continue;
        }

        // 打包结果对不上（接口把段落合并了），退化成逐段
        for (final key in chunk) {
          if (rateLimited || (isCancelled?.call() ?? false)) return;
          try {
            final out = await _withRetry(
              () => engine.translate(protected[key]!.text, target: target),
            );
            final raw = out.trim();
            if (raw.isEmpty) {
              drop([key], TranslationException('翻译结果为空'));
              tick(1);
            } else {
              emit(key, restoreMath(raw, protected[key]!.tokens));
            }
          } on RateLimitedException catch (e) {
            rateLimited = true;
            drop([key], e);
            tick(1);
            return;
          } on TranslationException catch (e) {
            // 单段失败就跳过，不让整页崩，同时把原因告诉调用方
            drop([key], e);
            tick(1);
          }
          await Future<void>.delayed(const Duration(milliseconds: 120));
        }
      }
    }

    await Future.wait(List.generate(3, (_) => worker()));
    advance();
    return result;
  }

  Future<String> _withRetry(Future<String> Function() run) async {
    var attempts = 0;
    while (true) {
      try {
        return await run();
      } on TranslationException catch (e) {
        attempts++;
        if (!e.retryable || attempts >= 3) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 700 * attempts));
      }
    }
  }

  /// 段落是不是已经是目标语言了。省一次请求，也避免把中文「翻译」成中文。
  /// 判断这段是不是已经是目标语言了。
  ///
  /// 只看汉字比例会误判：日文里汉字很多，日语文本对 zh 目标会被当成"已经是中文"
  /// 直接跳过。所以先认假名和谚文，再判断汉字。
  /// 给外部（比如列表翻译）复用：这段文本是不是已经是目标语言
  static bool isTargetLanguage(String text, String target) => _sameLanguage(text, target);

  static bool _sameLanguage(String text, String target) {
    final sample = text.length > 300 ? text.substring(0, 300) : text;
    if (sample.trim().isEmpty) return true;

    final cjk = _count(sample, r'[\u4e00-\u9fff]'); // 汉字
    final kana = _count(sample, r'[\u3040-\u30ff]'); // 平假名 + 片假名
    final hangul = _count(sample, r'[\uac00-\ud7af]'); // 谚文
    final latin = _count(sample, r'[A-Za-z]');

    final letters = cjk + kana + hangul + latin;
    if (letters == 0) return true; // 纯数字/符号/emoji

    final isJapanese = kana > 0 && kana >= letters * 0.05;
    final isKorean = hangul > 0;
    final isChinese = !isJapanese && !isKorean && cjk / letters > 0.3;

    if (target.startsWith('zh')) return isChinese;
    if (target == 'ja') return isJapanese;
    if (target == 'ko') return isKorean;
    // 目标其它语言（en 等）：拉丁字母为主才算同语言
    return !isJapanese && !isKorean && latin / letters > 0.6;
  }

  static int _count(String s, String pattern) =>
      RegExp(pattern).allMatches(s).length;

  /// FNV-1a：够短、够稳，不想为了个缓存 key 拉 crypto 包
  static String _hash(String s) {
    var h = 0x811c9dc5;
    for (final unit in s.codeUnits) {
      h ^= unit & 0xff;
      h = (h * 0x01000193) & 0xffffffff;
      h ^= (unit >> 8) & 0xff;
      h = (h * 0x01000193) & 0xffffffff;
    }
    return h.toRadixString(16);
  }
}
