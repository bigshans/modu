import 'dart:convert';

import 'package:http/http.dart' as http;

import 'net.dart';
import 'translation.dart';

/// 从供应商的 `/models` 接口拉取可用模型列表（OpenAI 兼容格式）。
///
/// 绝大多数供应商（OpenAI、DeepSeek、OpenRouter、Ollama、OpenCode Go 等）
/// 都认 `GET <base>/models`，返回 `{"data":[{"id":"..."}]}`；也有少数直接返回数组。
Future<List<String>> fetchAiModels({
  required String baseUrl,
  String apiKey = '',
  Map<String, String> headers = const {},
  http.Client? client,
}) async {
  final base = _modelsBase(baseUrl);
  if (base.isEmpty) {
    throw TranslationException('接口地址为空，无法获取模型列表');
  }
  final uri = Uri.parse('$base/models');
  final requestHeaders = {
    'Accept': 'application/json',
    ...headers,
    if (apiKey.trim().isNotEmpty) 'Authorization': 'Bearer ${apiKey.trim()}',
  };
  final res = client != null
      ? await client
          .get(uri, headers: requestHeaders)
          .timeout(const Duration(seconds: 20))
      : await Net.withFallback(
          (c) => c
              .get(uri, headers: requestHeaders)
              .timeout(const Duration(seconds: 20)),
          uri: uri,
        );

  if (res.statusCode == 429) throw RateLimitedException();
  if (res.statusCode != 200) {
    final raw = utf8.decode(res.bodyBytes, allowMalformed: true);
    var detail = raw;
    try {
      final map = jsonDecode(raw);
      final msg = (map['error'] is Map ? map['error']['message'] : null) ??
          (map['message'] ?? map['error']);
      if (msg is String && msg.trim().isNotEmpty) detail = msg.trim();
    } catch (_) {}
    if (detail.length > 160) detail = '${detail.substring(0, 160)}…';
    final hint =
        (res.statusCode == 401 || res.statusCode == 403) ? '（请检查 API Key）' : '';
    throw TranslationException(
      '获取模型失败 ${res.statusCode}$hint: $detail',
      retryable: res.statusCode >= 500,
    );
  }

  final body = utf8.decode(res.bodyBytes, allowMalformed: true);
  Object? decoded;
  try {
    decoded = jsonDecode(body);
  } catch (_) {
    throw TranslationException('模型列表不是 JSON');
  }

  final items = switch (decoded) {
    final Map map => switch (map['data'] ?? map['models']) {
      final List list => list,
      _ => const [],
    },
    final List list => list,
    _ => const [],
  };

  final out = <String>[];
  final seen = <String>{};
  for (final item in items) {
    String? id;
    if (item is Map) {
      final raw = item['id'] ?? item['name'] ?? item['model'];
      if (raw is String) id = raw.trim();
    } else if (item is String) {
      id = item.trim();
    }
    if (id == null || id.isEmpty) continue;
    if (seen.add(id)) out.add(id);
  }
  if (out.isEmpty) {
    throw TranslationException('接口没有返回可用模型');
  }
  return out;
}

String _modelsBase(String raw) {
  var base = raw.trim().replaceAll(RegExp(r'/+$'), '');
  if (base.endsWith('/chat/completions')) {
    base = base.substring(0, base.length - '/chat/completions'.length);
  }
  if (base.endsWith('/completions')) {
    base = base.substring(0, base.length - '/completions'.length);
  }
  return base;
}
