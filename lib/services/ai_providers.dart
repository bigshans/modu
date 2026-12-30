/// 一个常用 AI 供应商的预设：接口地址、默认模型和申请 API Key 的入口。
///
/// 都是 OpenAI 兼容协议，翻译和 AI 摘要共用同一套配置。
class AiProviderPreset {
  const AiProviderPreset({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.defaultModel,
    this.keyUrl,
    this.note = '',
    this.extraHeaders = const {},
  });

  final String id;
  final String name;
  final String baseUrl;
  final String defaultModel;
  final String? keyUrl;
  final String note;

  /// 有些供应商要求固定请求头（比如 OpenCode Go 的 x-opencode-session）。
  final Map<String, String> extraHeaders;

  bool get isCustom => id == 'custom';
}

const aiProviders = <AiProviderPreset>[
  AiProviderPreset(
    id: 'openai',
    name: 'OpenAI',
    baseUrl: 'https://api.openai.com/v1',
    defaultModel: 'gpt-4o-mini',
    keyUrl: 'https://platform.openai.com/api-keys',
  ),
  AiProviderPreset(
    id: 'deepseek',
    name: 'DeepSeek',
    baseUrl: 'https://api.deepseek.com/v1',
    defaultModel: 'deepseek-chat',
    keyUrl: 'https://platform.deepseek.com/api_keys',
  ),
  AiProviderPreset(
    id: 'moonshot',
    name: 'Kimi / 月之暗面',
    baseUrl: 'https://api.moonshot.cn/v1',
    defaultModel: 'moonshot-v1-8k',
    keyUrl: 'https://platform.moonshot.cn/console/api-keys',
  ),
  AiProviderPreset(
    id: 'zhipu',
    name: '智谱 GLM',
    baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
    defaultModel: 'glm-4-flash',
    keyUrl: 'https://open.bigmodel.cn/usercenter/apikeys',
  ),
  AiProviderPreset(
    id: 'qwen',
    name: '通义千问',
    baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    defaultModel: 'qwen-plus',
    keyUrl: 'https://bailian.console.aliyun.com/',
  ),
  AiProviderPreset(
    id: 'siliconflow',
    name: '硅基流动',
    baseUrl: 'https://api.siliconflow.cn/v1',
    defaultModel: 'Qwen/Qwen2.5-7B-Instruct',
    keyUrl: 'https://cloud.siliconflow.cn/account/ak',
  ),
  AiProviderPreset(
    id: 'openrouter',
    name: 'OpenRouter',
    baseUrl: 'https://openrouter.ai/api/v1',
    defaultModel: 'openai/gpt-4o-mini',
    keyUrl: 'https://openrouter.ai/keys',
  ),
  AiProviderPreset(
    id: 'groq',
    name: 'Groq',
    baseUrl: 'https://api.groq.com/openai/v1',
    defaultModel: 'llama-3.1-8b-instant',
    keyUrl: 'https://console.groq.com/keys',
  ),
  AiProviderPreset(
    id: 'gemini',
    name: 'Google Gemini',
    baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
    defaultModel: 'gemini-2.5-flash',
    keyUrl: 'https://aistudio.google.com/app/apikey',
  ),
  AiProviderPreset(
    id: 'opencodego',
    name: 'OpenCode Go',
    baseUrl: 'https://opencode.ai/inference/go/openai/v1',
    defaultModel: 'deepseek-v4-pro',
    keyUrl: 'https://opencode.ai/console/go',
    note: '模型列表会从接口实时拉取。',
    extraHeaders: {'x-opencode-session': 'modu-rss-reader'},
  ),
  AiProviderPreset(
    id: 'ollama',
    name: 'Ollama 本地',
    baseUrl: 'http://127.0.0.1:11434/v1',
    defaultModel: 'qwen2.5:7b',
    note: '本地模型不需要 API Key，先在本机把模型拉下来。',
  ),
  AiProviderPreset(
    id: 'custom',
    name: '自定义',
    baseUrl: '',
    defaultModel: '',
    note: '任意 OpenAI 兼容接口，填完整 base URL（通常以 /v1 结尾）。',
  ),
];

AiProviderPreset? aiProviderById(String? id) {
  for (final p in aiProviders) {
    if (p.id == id) return p;
  }
  return aiProviders.first; // 默认 OpenAI
}

/// 老用户没有保存过 aiProvider 时，按当前接口地址猜一个预设。
String inferAiProviderId(String? baseUrl) {
  final raw = (baseUrl ?? '').trim();
  if (raw.isEmpty) return 'custom';
  final norm = raw.replaceAll(RegExp(r'/+$'), '').toLowerCase();
  for (final p in aiProviders) {
    if (p.isCustom) continue;
    final b = p.baseUrl.replaceAll(RegExp(r'/+$'), '').toLowerCase();
    if (norm == b || norm.startsWith('$b/')) return p.id;
  }
  return 'custom';
}


/// 这个供应商（按 id 或接口地址）需要附带的额外请求头。
Map<String, String> aiExtraHeaders(String? providerId, String baseUrl) {
  final byId = providerId == null ? null : aiProviderById(providerId);
  if (byId != null && byId.extraHeaders.isNotEmpty) return byId.extraHeaders;
  final inferred = aiProviderById(inferAiProviderId(baseUrl));
  return inferred?.extraHeaders ?? const {};
}
