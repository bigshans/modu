import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/db.dart';
import '../data/feed_service.dart';
import '../data/models.dart';
import '../data/schedule.dart';
import '../services/ai_digest.dart';
import '../services/ai_providers.dart';
import '../services/ai_summary.dart';
import '../services/autostart.dart';
import '../services/custom_font.dart';
import '../services/desktop.dart';
import '../services/feed_icon_cache.dart';
import '../services/list_translation.dart';
import '../services/notifications.dart';
import '../services/net.dart';
import '../services/rsshub.dart';
import '../services/translation.dart';
import '../theme.dart';

final dbProvider = Provider<Db>(
  (ref) => throw UnimplementedError('main() 里 override'),
);

final feedServiceProvider = Provider<FeedService>(
  (ref) => FeedService(
    ref.watch(dbProvider),
    rsshubInstances: ref.watch(rssHubConfigProvider).instances,
    rsshubInstance: ref.watch(rssHubConfigProvider).active,
  ),
);

// ---------------------------------------------------------------- settings

class SettingsNotifier extends Notifier<TranslationSettings> {
  @override
  TranslationSettings build() {
    final db = ref.watch(dbProvider);
    final s = db.allSettings();
    final base = s['openaiBase'] ?? 'https://api.openai.com/v1';
    final provider = s['aiProvider'];
    final providerId = (provider != null && provider.isNotEmpty)
        ? provider
        : inferAiProviderId(base);
    return TranslationSettings(
      engine: s['engine'] ?? 'google',
      aiProvider: providerId,
      targetLang: s['targetLang'] ?? 'zh-CN',
      bilingual: (s['bilingual'] ?? '0') == '1',
      translationStyle: s['translateStyle'] ?? 'plain',
      autoTranslate: (s['autoTranslate'] ?? '0') == '1',
      autoSummary: (s['autoSummary'] ?? '0') == '1',
      aiFolderSuggest: (s['aiFolderSuggest'] ?? '1') == '1',
      aiDigestAuto: (s['aiDigestAuto'] ?? '0') == '1',
      aiDigestBatchSize:
          int.tryParse(s['aiDigestBatchSize'] ?? '') ?? defaultDigestBatchSize,
      aiDigestFocus: s['aiDigestFocus'] ?? '',
      aiDigestPrompt: s['aiDigestPrompt'] ?? '',
      summaryMinChars: int.tryParse(s['summaryMinChars'] ?? '') ?? 200,
      adBlock: (s['adBlock'] ?? '1') == '1',
      translatePrompt: s['translatePrompt'] ?? '',
      summaryPrompt: s['summaryPrompt'] ?? '',
      libreBase: s['libreBase'] ?? 'https://libretranslate.com',
      libreKey: s['libreKey'] ?? '',
      openaiBase: base,
      openaiKey: s['openaiKey'] ?? '',
      openaiModel: s['openaiModel'] ?? 'gpt-4o-mini',
    );
  }

  void update(TranslationSettings next) {
    final db = ref.read(dbProvider);
    final previous = state;
    db.setSetting('engine', next.engine);
    db.setSetting('aiProvider', next.aiProvider);
    db.setSetting('targetLang', next.targetLang);
    db.setSetting('bilingual', next.bilingual ? '1' : '0');
    db.setSetting('translateStyle', next.translationStyle);
    db.setSetting('autoTranslate', next.autoTranslate ? '1' : '0');
    db.setSetting('autoSummary', next.autoSummary ? '1' : '0');
    db.setSetting('aiFolderSuggest', next.aiFolderSuggest ? '1' : '0');
    db.setSetting('aiDigestAuto', next.aiDigestAuto ? '1' : '0');
    db.setSetting('aiDigestBatchSize', '${next.aiDigestBatchSize}');
    db.setSetting('aiDigestFocus', next.aiDigestFocus);
    db.setSetting('aiDigestPrompt', next.aiDigestPrompt);
    db.setSetting('summaryMinChars', '${next.summaryMinChars}');
    db.setSetting('adBlock', next.adBlock ? '1' : '0');
    db.setSetting('translatePrompt', next.translatePrompt);
    db.setSetting('summaryPrompt', next.summaryPrompt);
    db.setSetting('libreBase', next.libreBase);
    db.setSetting('libreKey', next.libreKey);
    db.setSetting('openaiBase', next.openaiBase);
    db.setSetting('openaiKey', next.openaiKey);
    db.setSetting('openaiModel', next.openaiModel);
    // 记住每个供应商各自的 key / 模型，切来切去不用重新填、也不用重新选
    if (next.aiProvider != previous.aiProvider) {
      db.setSetting('aiKey_${previous.aiProvider}', previous.openaiKey);
      db.setSetting('aiModel_${previous.aiProvider}', previous.openaiModel);
      if (previous.aiProvider == 'custom') {
        db.setSetting('aiBase_custom', previous.openaiBase);
      }
    }
    db.setSetting('aiKey_${next.aiProvider}', next.openaiKey);
    db.setSetting('aiModel_${next.aiProvider}', next.openaiModel);
    if (next.aiProvider == 'custom') {
      db.setSetting('aiBase_custom', next.openaiBase);
    }
    state = next;
  }

  /// 切换常用 AI 供应商：填入接口，并换回这个供应商之前用的 key 和模型。
  void selectAiProvider(String id) {
    final preset = aiProviderById(id);
    if (preset == null) return;
    final db = ref.read(dbProvider);
    final previous = state;
    if (preset.id == previous.aiProvider) return;

    db.setSetting('aiKey_${previous.aiProvider}', previous.openaiKey);
    db.setSetting('aiModel_${previous.aiProvider}', previous.openaiModel);
    if (previous.aiProvider == 'custom') {
      db.setSetting('aiBase_custom', previous.openaiBase);
    }

    String base;
    String model;
    String key;
    if (preset.isCustom) {
      base = db.setting('aiBase_custom') ?? '';
      model = db.setting('aiModel_custom') ?? '';
      key = db.setting('aiKey_custom') ?? '';
    } else {
      base = preset.baseUrl;
      final savedModel = db.setting('aiModel_${preset.id}') ?? '';
      model = savedModel.isEmpty ? preset.defaultModel : savedModel;
      key = db.setting('aiKey_${preset.id}') ?? '';
    }

    final next = previous.copyWith(
      aiProvider: preset.id,
      openaiBase: base,
      openaiModel: model,
      openaiKey: key,
    );
    db.setSetting('aiProvider', next.aiProvider);
    db.setSetting('openaiBase', next.openaiBase);
    db.setSetting('openaiModel', next.openaiModel);
    db.setSetting('openaiKey', next.openaiKey);
    db.setSetting('aiModel_${next.aiProvider}', next.openaiModel);
    db.setSetting('aiKey_${next.aiProvider}', next.openaiKey);
    if (next.aiProvider == 'custom') {
      db.setSetting('aiBase_custom', next.openaiBase);
    }
    state = next;
  }
}

final settingsProvider =
    NotifierProvider<SettingsNotifier, TranslationSettings>(
      SettingsNotifier.new,
    );

final translationServiceProvider = Provider<TranslationService>((ref) {
  final s = ref.watch(settingsProvider);
  final TranslationEngine engine = switch (s.engine) {
    'openai' => OpenAiCompatEngine(
      baseUrl: s.openaiBase,
      apiKey: s.openaiKey,
      model: s.openaiModel,
      headers: aiExtraHeaders(s.aiProvider, s.openaiBase),
      translatePrompt: s.translatePrompt,
    ),
    'mymemory' => MyMemoryEngine(),
    'libretranslate' => LibreTranslateEngine(
      baseUrl: s.libreBase,
      apiKey: s.libreKey,
    ),
    _ => GoogleEngine(),
  };
  return TranslationService(engine: engine);
});

/// AI 摘要使用「AI 供应商」配置，和翻译选 Google 还是 LLM 无关。
final aiSummarizerProvider = Provider<AiSummarizer>((ref) {
  final s = ref.watch(settingsProvider);
  return AiSummarizer.fromSettings(s);
});

/// 列表翻译的状态：界面上给一点点反馈，失败也别闷着
class ListTranslationState {
  const ListTranslationState({this.running = false, this.error});
  final bool running;
  final String? error;
}

/// 拉订阅后顺手翻译「列表」：标题 + 摘要。语言/引擎跟阅读页的翻译设置同一套。
class ListTranslationNotifier extends Notifier<ListTranslationState> {
  /// 正在翻的文章 id。刷新和「进列表补翻」会并发调 translate()，
  /// 集合放这里而不是 ListTranslator 实例里，才能真正去重。
  final Set<int> _inFlight = {};

  /// 并发调用计数：全部跑完之前 running 保持 true
  int _active = 0;

  @override
  ListTranslationState build() {
    ref.onDispose(_inFlight.clear);
    return const ListTranslationState();
  }

  Future<void> translate(Iterable<int> ids) async {
    final list = ids.toList(growable: false);
    if (list.isEmpty) return;

    final translator = ListTranslator(
      db: ref.read(dbProvider),
      service: ref.read(translationServiceProvider),
      settings: ref.read(settingsProvider),
      inFlight: _inFlight,
      onTranslated: (article) =>
          ref.read(articlesProvider.notifier).applyUpdated(article),
      onError: (message) {
        if (ref.mounted) {
          state = ListTranslationState(running: _active > 0, error: message);
        }
      },
    );

    _active++;
    if (ref.mounted) {
      state = ListTranslationState(running: true, error: state.error);
    }
    try {
      await translator.translate(list);
    } finally {
      _active--;
      if (ref.mounted && _active == 0) {
        state = state.error == null
            ? const ListTranslationState()
            : ListTranslationState(error: state.error);
      }
    }
  }
}

final listTranslatorProvider =
    NotifierProvider<ListTranslationNotifier, ListTranslationState>(
      ListTranslationNotifier.new,
    );

/// 代理。这台机器上访问 Google 必须走本地代理，所以单独抽出来放设置页。
class ProxyNotifier extends Notifier<String> {
  @override
  String build() => ref.watch(dbProvider).setting('proxy') ?? '';

  void set(String v) {
    ref.read(dbProvider).setSetting('proxy', v.trim());
    Net.setProxy(v);
    state = v.trim();
  }
}

final proxyProvider = NotifierProvider<ProxyNotifier, String>(
  ProxyNotifier.new,
);

/// 打开应用时要不要顺手把 RSSHub 实例列表跟官方对一下（测试里关掉）
final rssHubAutoRefreshProvider = Provider<bool>((ref) => true);

/// 拉官方实例列表的入口（单测里可以替换，不去联网）
final rssHubOfficialFetcherProvider =
    Provider<Future<({List<String> instances, String? error})> Function()>(
      (ref) => RssHub.fetchOfficialInstances,
    );

/// RSSHub 的实例配置：候选清单 + 当前选中的那一个。
///
/// 候选按来源分两份存，谁也不能动谁的：
/// - [mine]：自己加的（自建、内网、别人给的地址），只有自己增删才会变；
/// - [remote]：从官方文档拉的，一天对一次，拉到新的就整份换掉。
/// 以前两份混在一个列表里，刷新时官方列表一盖，自己加的就没了。
///
/// 同一时刻只会用一个实例（订阅地址、站点规则、换实例都是围着它转），
/// 其余实例只是「随时能切过去」的候选，所以这里是单选而不是优先级列表。
class RssHubConfig {
  const RssHubConfig({
    required this.mine,
    required this.remote,
    this.hidden = const [],
    this.selected,
  });

  static const empty = RssHubConfig(mine: [], remote: []);

  final List<String> mine;
  final List<String> remote;

  /// 官方列表里有、但自己删掉的：刷新时不再加回来
  final List<String> hidden;
  final String? selected;

  /// 全部候选：自己加的在前，接着是官方列表里没被删掉的
  List<String> get instances => [
    ...mine,
    ...remote.where((b) => !mine.contains(b) && !hidden.contains(b)),
  ];

  /// 真正在用的实例（没显式选过就用第一个）
  String? get active =>
      selected ?? (instances.isEmpty ? null : instances.first);
}

class RssHubConfigNotifier extends Notifier<RssHubConfig> {
  /// 官方列表（远程拉的）。老版本把自己加的也混存在这里。
  static const _listKey = 'rsshubInstances';

  /// 老版本的「手动维护」开关，只为了让升级时把旧数据拆干净，不再使用
  static const _legacyCustomKey = 'rsshubInstancesCustom';

  /// 自己加的
  static const _mineKey = 'rsshubInstancesMine';

  /// 官方有、但自己删掉的
  static const _hiddenKey = 'rsshubInstancesHidden';
  static const _selectedKey = 'rsshubInstance';
  static const _fetchedKey = 'rsshubInstancesFetchedAt';
  static const _ttl = Duration(days: 1);

  bool _refreshing = false;

  @override
  RssHubConfig build() {
    final db = ref.watch(dbProvider);
    _migrate(db);
    if (_needsRefresh(db, db.setting(_listKey))) _refreshSoon();
    return _configFrom(db);
  }

  static ({List<String> instances, List<String> invalid}) _parse(String? raw) =>
      RssHub.parseInstances(raw ?? RssHub.defaultInstances.join('\n'));

  /// 读一份只归用户管的列表（自己加的 / 自己删的）。没存过就是空，
  /// 不能走 [_parse]：那会把内置默认值当成列表内容。
  static List<String> _own(Db db, String key) =>
      RssHub.parseInstances(db.setting(key) ?? '').instances;

  /// 老版本把两份混在 `rsshubInstances` 里，刷新时会盖掉自己加的。
  /// 第一次跑新版本时先拆一次：不在内置默认里的都先算自己加的，
  /// 等从官方拉到完整列表，再把其中官方也有的挪回远程那份（见 [refreshRemote]）。
  void _migrate(Db db) {
    if (db.setting(_mineKey) != null) return;
    final legacy = _parse(db.setting(_listKey)).instances;
    final mine = legacy.where((b) => !RssHub.defaultInstances.contains(b));
    db.setSetting(_mineKey, mine.join('\n'));
    // 老版本手动维护过的，缺了的默认实例当作用户删过，别刷新时又冒出来
    if (db.setting(_legacyCustomKey) == '1') {
      final hidden = RssHub.defaultInstances.where(
        (b) => !legacy.contains(b),
      );
      db.setSetting(_hiddenKey, hidden.join('\n'));
    }
  }

  RssHubConfig _configFrom(Db db) {
    final mine = _own(db, _mineKey);
    final remote = _parse(db.setting(_listKey)).instances;
    final hidden = _own(db, _hiddenKey);
    final all = RssHubConfig(mine: mine, remote: remote, hidden: hidden).instances;
    final want = db.setting(_selectedKey);
    // 列表全被删空时不能直接返回 empty：hidden 得留着，
    // 否则下次加实例会把之前移出的官方实例一并放回来
    return RssHubConfig(
      mine: mine,
      remote: remote,
      hidden: hidden,
      selected: all.isEmpty
          ? null
          : ((want != null && all.contains(want)) ? want : all.first),
    );
  }

  /// 改完设置后统一从这里重算，选中项合不合法也一起处理
  void _sync() {
    if (ref.mounted) state = _configFrom(ref.read(dbProvider));
  }

  DateTime? fetchedAt(Db db) {
    final at = int.tryParse(db.setting(_fetchedKey) ?? '');
    return at == null || at <= 0
        ? null
        : DateTime.fromMillisecondsSinceEpoch(at);
  }

  bool _needsRefresh(Db db, String? saved) {
    if (!ref.read(rssHubAutoRefreshProvider)) return false;
    if (saved == null || saved.trim().isEmpty) return true;
    final at = fetchedAt(db);
    return at == null || DateTime.now().difference(at) > _ttl;
  }

  void _refreshSoon() {
    if (_refreshing) return;
    _refreshing = true;
    Future.microtask(() async {
      try {
        await refreshRemote();
      } finally {
        _refreshing = false;
      }
    });
  }

  /// 从官方文档拉一次官方列表。只换远程那一份：自己加的不动，
  /// 选中项不变，订阅地址也不动。
  Future<({List<String> instances, String? error})> refreshRemote() async {
    final r = await ref.read(rssHubOfficialFetcherProvider)();
    if (r.instances.isEmpty) {
      return (instances: const <String>[], error: r.error);
    }
    if (!ref.mounted) return (instances: const <String>[], error: null);
    final db = ref.read(dbProvider);
    final remote = r.instances;
    // 官方也有的就不算「自己加的」了：老版本合并存的列表靠这一步拆干净
    final mine = state.mine.where((b) => !remote.contains(b)).toList();
    // 正在用的实例两边都没有（官方把它下架了）：归到自己加的，别把人切走
    final current = state.selected;
    if (current != null &&
        !remote.contains(current) &&
        !mine.contains(current)) {
      mine.add(current);
    }
    db.setSetting(_listKey, remote.join('\n'));
    db.setSetting(_mineKey, mine.join('\n'));
    db.setSetting(_fetchedKey, '${DateTime.now().millisecondsSinceEpoch}');
    _sync();
    return (instances: state.instances, error: null);
  }

  /// 换实例：订阅地址整体挪过去，路由部分不动
  int select(String base) {
    final one = RssHub.normalize(base);
    if (one == null) return 0;
    final db = ref.read(dbProvider);
    // 两边都没有的地址算自己加的
    final mine = [...state.mine];
    if (!state.remote.contains(one) && !mine.contains(one)) {
      mine.add(one);
      db.setSetting(_mineKey, mine.join('\n'));
    }
    _unhide(one);
    db.setSetting(_selectedKey, one);
    _sync();
    db.adoptRssHubInstances(state.instances);
    final moved = db.repointRssHubInstances(one);
    ref.read(feedsProvider.notifier).reload();
    return moved;
  }

  /// 之前删掉、现在又选回来的官方实例，从「已删」里放出来
  void _unhide(String base) {
    final hidden = state.hidden.where((b) => b != base).toList();
    if (hidden.length == state.hidden.length) return;
    ref.read(dbProvider).setSetting(_hiddenKey, hidden.join('\n'));
  }

  /// 加一个实例：记到「自己加的」里并直接选用它
  ({List<String> invalid, int moved}) add(String raw) {
    final parsed = _parse(raw);
    if (parsed.instances.isEmpty) {
      return (
        invalid: parsed.invalid.isEmpty ? [raw.trim()] : parsed.invalid,
        moved: 0,
      );
    }
    final one = parsed.instances.first;
    final db = ref.read(dbProvider);
    // 官方列表里本来就有的不用重复加，选中它就行
    final mine = [...state.mine];
    if (!state.remote.contains(one) && !mine.contains(one)) {
      mine.add(one);
      db.setSetting(_mineKey, mine.join('\n'));
    }
    _unhide(one);
    db.setSetting(_selectedKey, one);
    _sync();
    db.adoptRssHubInstances(state.instances);
    final moved = db.repointRssHubInstances(one);
    ref.read(feedsProvider.notifier).reload();
    return (invalid: parsed.invalid, moved: moved);
  }

  /// 删掉一个实例；删的正好是当前在用的，就切到列表里的下一个
  int remove(String base) {
    final db = ref.read(dbProvider);
    final mine = state.mine.where((b) => b != base).toList();
    // 官方列表里的删了要记一笔，不然下次刷新又加回来
    final hidden = {...state.hidden, if (state.remote.contains(base)) base};
    db.setSetting(_mineKey, mine.join('\n'));
    db.setSetting(_hiddenKey, hidden.join('\n'));

    final was = state.active;
    _sync();
    var moved = 0;
    final now = state.active;
    if (now != was) {
      db.setSetting(_selectedKey, now ?? '');
      db.adoptRssHubInstances(state.instances);
      if (now != null) moved = db.repointRssHubInstances(now);
    }
    ref.read(feedsProvider.notifier).reload();
    return moved;
  }

  /// 弹窗点「取消」：把用户能改的三样（加的、删的、选中的）退回打开弹窗前的样子。
  /// 官方列表归刷新管，这里不碰。期间改过的订阅地址会再挪回来，所以取消是真取消。
  void restore(RssHubConfig snapshot) {
    final db = ref.read(dbProvider);
    db.setSetting(_mineKey, snapshot.mine.join('\n'));
    db.setSetting(_hiddenKey, snapshot.hidden.join('\n'));
    db.setSetting(_selectedKey, snapshot.selected ?? '');
    _sync();
    if (state.active case final one?) {
      db.adoptRssHubInstances(state.instances);
      db.repointRssHubInstances(one);
    }
    ref.read(feedsProvider.notifier).reload();
  }

  /// 「恢复官方列表」：把自己删掉的官方实例放回来，再跟官方对一次。
  /// 自己加的不动，正在用的实例也不换。
  Future<String?> reset() async {
    final db = ref.read(dbProvider);
    db.setSetting(_hiddenKey, '');
    _sync();
    final r = await refreshRemote();
    return r.error;
  }
}

final rssHubConfigProvider =
    NotifierProvider<RssHubConfigNotifier, RssHubConfig>(
      RssHubConfigNotifier.new,
    );

/// 定时更新间隔（分钟）。0 = 只手动更新。
class RefreshIntervalNotifier extends Notifier<int> {
  @override
  int build() =>
      int.tryParse(
        ref.watch(dbProvider).setting('refreshInterval') ??
            '$kDefaultRefreshMinutes',
      ) ??
      kDefaultRefreshMinutes;

  void set(int minutes) {
    ref.read(dbProvider).setSetting('refreshInterval', '$minutes');
    state = minutes;
  }
}

final refreshIntervalProvider = NotifierProvider<RefreshIntervalNotifier, int>(
  RefreshIntervalNotifier.new,
);

/// 浏览到（可见/悬停）就自动标已读，Folo 式
class AutoReadOnViewNotifier extends Notifier<bool> {
  @override
  bool build() =>
      (ref.watch(dbProvider).setting('autoReadOnView') ?? '1') == '1';

  void set(bool v) {
    ref.read(dbProvider).setSetting('autoReadOnView', v ? '1' : '0');
    state = v;
  }
}

final autoReadOnViewProvider = NotifierProvider<AutoReadOnViewNotifier, bool>(
  AutoReadOnViewNotifier.new,
);

/// 后台更新发现新文章时发系统通知（手动刷新不提醒）
class NotifyUpdatesNotifier extends Notifier<bool> {
  @override
  bool build() =>
      (ref.watch(dbProvider).setting('notifyUpdates') ?? '1') == '1';

  void set(bool v) {
    ref.read(dbProvider).setSetting('notifyUpdates', v ? '1' : '0');
    if (v) unawaited(Notifications.requestPermission());
    state = v;
  }
}

final notifyUpdatesProvider = NotifierProvider<NotifyUpdatesNotifier, bool>(
  NotifyUpdatesNotifier.new,
);

/// 点通知时请求「跳到最新文章」：每次点一下 +1，首页监听这个计数。
/// 用计数而不是布尔，是为了冷启动时也能被首页在 initState 里消费一次。
class OpenLatestRequestNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void request() => state = state + 1;
}

final openLatestRequestProvider =
    NotifierProvider<OpenLatestRequestNotifier, int>(
      OpenLatestRequestNotifier.new,
    );

/// 正文抓取策略：feed 给了全文就别再去爬网页
enum FetchPolicy { auto, always, never }

class FetchPolicyNotifier extends Notifier<FetchPolicy> {
  @override
  FetchPolicy build() {
    final v = ref.watch(dbProvider).setting('fetchPolicy');
    return switch (v) {
      'always' => FetchPolicy.always,
      'never' => FetchPolicy.never,
      _ => FetchPolicy.auto,
    };
  }

  void set(FetchPolicy p) {
    ref.read(dbProvider).setSetting('fetchPolicy', p.name);
    state = p;
  }
}

final fetchPolicyProvider = NotifierProvider<FetchPolicyNotifier, FetchPolicy>(
  FetchPolicyNotifier.new,
);

/// 关闭窗口时收进托盘（桌面端）
class CloseToTrayNotifier extends Notifier<bool> {
  @override
  bool build() {
    final saved = ref.watch(dbProvider).setting('closeToTray');
    if (saved == null) return isDesktop;
    return saved == '1';
  }

  void set(bool v) {
    ref.read(dbProvider).setSetting('closeToTray', v ? '1' : '0');
    state = v;
  }
}

final closeToTrayProvider = NotifierProvider<CloseToTrayNotifier, bool>(
  CloseToTrayNotifier.new,
);

/// 开机自启动（Linux / Windows 桌面）。以系统里实际存在的那条自启动项为准
class AutoStartNotifier extends Notifier<bool> {
  @override
  bool build() {
    if (!AutoStart.supported) return false;
    return AutoStart.isEnabled;
  }

  /// 返回 null 表示成功，否则是给人看的错误说明
  Future<String?> set(bool v) async {
    final err = await AutoStart.apply(
      enabled: v,
      minimized: ref.read(startMinimizedProvider),
    );
    if (err != null) return err;
    if (ref.mounted) state = AutoStart.isEnabled;
    return null;
  }
}

final autoStartProvider = NotifierProvider<AutoStartNotifier, bool>(
  AutoStartNotifier.new,
);

/// 自启动时最小化到托盘（不弹窗口）。只影响自启动那一次，手动打开照常显示
class StartMinimizedNotifier extends Notifier<bool> {
  @override
  bool build() =>
      (ref.watch(dbProvider).setting('startMinimized') ?? '0') == '1';

  /// 返回 null 表示成功，否则是给人看的错误说明
  Future<String?> set(bool v) async {
    ref.read(dbProvider).setSetting('startMinimized', v ? '1' : '0');
    state = v;
    if (!AutoStart.supported || !ref.read(autoStartProvider)) return null;
    // 自启动项已经在了：把 Exec 里的 --minimized 跟着改掉
    return AutoStart.apply(enabled: true, minimized: v);
  }
}

final startMinimizedProvider = NotifierProvider<StartMinimizedNotifier, bool>(
  StartMinimizedNotifier.new,
);

/// 正文字体（衬线 / 无衬线 / 楷体 / 系统 / 自定义）
class ReaderFontNotifier extends Notifier<ReaderFont> {
  @override
  ReaderFont build() =>
      ReaderFont.fromName(ref.watch(dbProvider).setting('readerFont'));

  void set(ReaderFont font) {
    ref.read(dbProvider).setSetting('readerFont', font.name);
    state = font;
  }
}

final readerFontProvider = NotifierProvider<ReaderFontNotifier, ReaderFont>(
  ReaderFontNotifier.new,
);

/// 选中的「系统字体」家族名（只在 ReaderFont.system 下生效）
class ReaderFontFamilyNotifier extends Notifier<String?> {
  @override
  String? build() {
    final v = ref.watch(dbProvider).setting('readerFontFamily');
    return (v == null || v.isEmpty) ? null : v;
  }

  void set(String? family) {
    final v = (family ?? '').trim();
    ref.read(dbProvider).setSetting('readerFontFamily', v);
    state = v.isEmpty ? null : v;
  }
}

final readerFontFamilyProvider =
    NotifierProvider<ReaderFontFamilyNotifier, String?>(
      ReaderFontFamilyNotifier.new,
    );

/// 正文字号缩放：0.8 ~ 1.5，默认 1.0（在默认正文字号上按比例缩放，只影响文章正文）
class ReaderFontScaleNotifier extends Notifier<double> {
  static const double min = 0.8;
  static const double max = 1.5;
  static const double step = 0.1;
  static const double normal = 1.0;

  @override
  double build() {
    final v = double.tryParse(
      ref.watch(dbProvider).setting('readerFontScale') ?? '',
    );
    if (v == null) return normal;
    return v.clamp(min, max).toDouble();
  }

  void set(double v) {
    final next = (v.clamp(min, max) * 100).round() / 100;
    ref.read(dbProvider).setSetting('readerFontScale', next.toStringAsFixed(2));
    state = next;
  }

  void increase() => set(state + step);
  void decrease() => set(state - step);
}

final readerFontScaleProvider =
    NotifierProvider<ReaderFontScaleNotifier, double>(
      ReaderFontScaleNotifier.new,
    );

/// 正文栏宽度：auto 时铺满可视区域，否则以 width（px）作为最大宽度
@immutable
class ReaderWidth {
  const ReaderWidth({required this.width, this.auto = false});
  final double width;
  final bool auto;

  @override
  bool operator ==(Object other) =>
      other is ReaderWidth && other.width == width && other.auto == auto;

  @override
  int get hashCode => Object.hash(width, auto);
}

class ReaderWidthNotifier extends Notifier<ReaderWidth> {
  static const double min = 480;
  static const double max = 1400;
  static const double step = 40;
  static const double normal = 680;

  @override
  ReaderWidth build() {
    final db = ref.watch(dbProvider);
    final v = double.tryParse(db.setting('readerWidth') ?? '');
    final width = v == null ? normal : v.clamp(min, max).toDouble();
    return ReaderWidth(
      width: width,
      auto: db.setting('readerWidthAuto') == '1',
    );
  }

  void setAuto(bool auto) {
    ref.read(dbProvider).setSetting('readerWidthAuto', auto ? '1' : '0');
    state = ReaderWidth(width: state.width, auto: auto);
  }

  void set(double v) {
    final next = v.clamp(min, max).roundToDouble();
    final db = ref.read(dbProvider);
    db.setSetting('readerWidth', next.toStringAsFixed(0));
    db.setSetting('readerWidthAuto', '0');
    state = ReaderWidth(width: next);
  }
}

final readerWidthProvider = NotifierProvider<ReaderWidthNotifier, ReaderWidth>(
  ReaderWidthNotifier.new,
);

/// 自定义字体：存路径 + 加载状态
class CustomFontState {
  const CustomFontState({this.path, this.loaded = false, this.error});
  final String? path;
  final bool loaded;
  final String? error;

  String get fileName => path == null ? '' : path!.split('/').last;
}

class CustomFontNotifier extends Notifier<CustomFontState> {
  @override
  CustomFontState build() {
    final path = ref.watch(dbProvider).setting('customFontPath');
    if (path == null || path.isEmpty) return const CustomFontState();
    // build 里不能直接 await，排到下一个微任务再加载
    Future.microtask(() => _load(path));
    return CustomFontState(path: path);
  }

  Future<void> _load(String path) async {
    try {
      await CustomFont.load(path);
      state = CustomFontState(path: path, loaded: true);
    } catch (e) {
      state = CustomFontState(
        path: path,
        error: '$e'.replaceFirst('FormatException: ', ''),
      );
    }
  }

  /// 选文件 → 拷贝 → 加载。返回是否成功
  Future<bool> pickAndLoad() async {
    try {
      final picked = await CustomFont.pickFile();
      if (picked == null) return false;
      if (!CustomFont.looksLikeFont(picked)) {
        state = CustomFontState(
          path: state.path,
          error: '请选择 ttf / otf / ttc / woff 字体文件',
        );
        return false;
      }
      final copied = await CustomFont.importFile(picked);
      ref.read(dbProvider).setSetting('customFontPath', copied);
      await _load(copied);
      return state.loaded;
    } catch (e) {
      state = CustomFontState(path: state.path, error: '$e');
      return false;
    }
  }

  void clear() {
    ref.read(dbProvider).setSetting('customFontPath', '');
    state = const CustomFontState();
  }
}

final customFontProvider =
    NotifierProvider<CustomFontNotifier, CustomFontState>(
      CustomFontNotifier.new,
    );

/// 正文最终生效的字体（自定义没加载成功时回落到衬线，不会变成豆腐块）
final readingFontProvider = Provider<FontSpec>((ref) {
  final choice = ref.watch(readerFontProvider);
  if (choice == ReaderFont.custom) {
    final custom = ref.watch(customFontProvider);
    if (custom.loaded) {
      return const FontSpec('ReaderFontCustom', [
        'Noto Serif CJK SC',
        'LXGW WenKai',
        'Songti SC',
        'Georgia',
      ]);
    }
    return ReaderFont.serif.spec;
  }
  if (choice == ReaderFont.system) {
    final family = ref.watch(readerFontFamilyProvider);
    if (family != null && family.isNotEmpty) {
      // 用户挑的具体系统字体；缺字时仍由系统兜底
      return FontSpec(family, const []);
    }
    // Windows 上不指定字族会回退到宋体，系统默认直接给微软雅黑 UI
    if (defaultTargetPlatform == TargetPlatform.windows) {
      return const FontSpec(kWindowsUiFontFamily, kWindowsUiFontFallback);
    }
    return const FontSpec(null, []);
  }
  return choice.spec;
});

/// 主题色。null = 用内置那套（纸红）；选了就存成 #RRGGBB
final accentColorProvider = NotifierProvider<AccentColorNotifier, Color?>(
  AccentColorNotifier.new,
);

class AccentColorNotifier extends Notifier<Color?> {
  static const _key = 'accentColor';

  @override
  Color? build() =>
      parseAccentColor(ref.watch(dbProvider).setting(_key));

  void set(Color? color) {
    ref
        .read(dbProvider)
        .setSetting(_key, color == null ? '' : formatHexColor(color));
    state = color;
  }
}

/// 阅读字体 / 主题跟随系统
final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(
  ThemeModeNotifier.new,
);

class ThemeModeNotifier extends Notifier<ThemeMode> {
  @override
  ThemeMode build() {
    final v = ref.watch(dbProvider).setting('themeMode');
    return switch (v) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  }

  void set(ThemeMode mode) {
    ref.read(dbProvider).setSetting('themeMode', mode.name);
    state = mode;
  }
}

/// 界面整体缩放：0.8 ~ 1.2（以 1.0 为中心对称），存在 settings 表里
final uiScaleProvider = NotifierProvider<UiScaleNotifier, double>(
  UiScaleNotifier.new,
);

class UiScaleNotifier extends Notifier<double> {
  static const min = 0.8;
  static const max = 1.2;
  static const step = 0.1;

  @override
  double build() {
    final v = double.tryParse(ref.watch(dbProvider).setting('uiScale') ?? '');
    if (v == null) return 1.0;
    return v.clamp(min, max).toDouble();
  }

  void set(double v) {
    final next = (v.clamp(min, max) * 100).round() / 100;
    ref.read(dbProvider).setSetting('uiScale', next.toStringAsFixed(2));
    state = next;
  }
}

// --------------------------------------------------------------- selection

enum FeedFilter { all, unread, starred }

@immutable
class Selection {
  const Selection({this.feedId, this.folder, this.filter = FeedFilter.all});
  final int? feedId;

  /// 选中某个文件夹时，feedId 为 null
  final String? folder;
  final FeedFilter filter;

  bool get isAll => feedId == null && (folder == null || folder!.isEmpty);
}

class SelectionNotifier extends Notifier<Selection> {
  @override
  Selection build() => const Selection();

  void selectFeed(int? id) =>
      state = Selection(feedId: id, filter: state.filter);

  void selectFolder(String? name) =>
      state = Selection(folder: name, filter: state.filter);

  void setFilter(FeedFilter f) =>
      state = Selection(feedId: state.feedId, folder: state.folder, filter: f);
}

final selectionProvider = NotifierProvider<SelectionNotifier, Selection>(
  SelectionNotifier.new,
);

// ------------------------------------------------------------ date filter

/// 列表的日期筛选：只看某一天或某个日期区间内的文章。
///
/// [from] / [to] 都只保留到「天」（本地时区当天 00:00），查询时再换算成
/// 毫秒时间戳：起始当天 00:00（含）到结束日期的次日 00:00（不含）。
@immutable
class DateFilter {
  /// 传进来的时间只保留年月日（本地时区当天 00:00）。
  DateFilter({DateTime? from, DateTime? to})
    : from = from == null ? null : dayOf(from),
      to = to == null ? null : dayOf(to);

  final DateTime? from;
  final DateTime? to;

  bool get isActive => from != null || to != null;

  /// 开始时间（含）的毫秒时间戳，直接传给 Db 的 dateFrom
  int? get fromMillis => from?.millisecondsSinceEpoch;

  /// 结束日期次日零点的毫秒时间戳（不含），直接传给 Db 的 dateTo
  int? get toMillis {
    final t = to;
    if (t == null) return null;
    // 用日期构造而不是 add(Duration(days: 1))，夏令时切换时也不会偏一小时
    return DateTime(t.year, t.month, t.day + 1).millisecondsSinceEpoch;
  }

  /// 界面上显示的文字：单日只显示一个日期，区间用 ~ 连接
  String get label {
    String d(DateTime v) =>
        '${v.year}-${_two(v.month)}-${_two(v.day)}';
    final f = from;
    final t = to;
    if (f != null && t != null) {
      if (_sameDay(f, t)) return d(f);
      return '${d(f)} ~ ${d(t)}';
    }
    if (f != null) return '${d(f)} 起';
    if (t != null) return '至 ${d(t)}';
    return '';
  }

  /// 只取年月日（丢掉时分秒和时区差异）
  static DateTime dayOf(DateTime d) => DateTime(d.year, d.month, d.day);

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  static String _two(int n) => n.toString().padLeft(2, '0');

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DateFilter && other.from == from && other.to == to;

  @override
  int get hashCode => Object.hash(from, to);
}

class DateFilterNotifier extends Notifier<DateFilter> {
  @override
  DateFilter build() => DateFilter();

  /// 设置开始/结束日期；两端都有且开始晚于结束时自动对调，保证 from <= to
  void setRange({DateTime? from, DateTime? to}) {
    var f = from == null ? null : DateFilter.dayOf(from);
    var t = to == null ? null : DateFilter.dayOf(to);
    if (f != null && t != null && f.isAfter(t)) {
      final tmp = f;
      f = t;
      t = tmp;
    }
    state = DateFilter(from: f, to: t);
  }

  void setFrom(DateTime? d) => setRange(from: d, to: state.to);

  void setTo(DateTime? d) => setRange(from: state.from, to: d);

  /// 只看某一天
  void setDay(DateTime d) => setRange(from: d, to: d);

  void clear() => state = DateFilter();
}

final dateFilterProvider =
    NotifierProvider<DateFilterNotifier, DateFilter>(DateFilterNotifier.new);

// ------------------------------------------------------------------ feeds

class FeedsNotifier extends Notifier<List<Feed>> {
  @override
  List<Feed> build() {
    final feeds = ref.watch(dbProvider).feeds();
    // 退订 / 换了图标地址后，落盘的旧图标顺手清掉
    unawaited(
      FeedIconCache.sweep([
        for (final f in feeds)
          FeedIconCache.seedFor(
            iconUrl: f.iconUrl,
            siteUrl: f.siteUrl,
            title: f.title,
          ),
      ]),
    );
    return feeds;
  }

  void reload() => state = ref.read(dbProvider).feeds();

  Feed? byId(int id) {
    for (final f in state) {
      if (f.id == id) return f;
    }
    return null;
  }

  /// 把 [draggedId] 插到 [targetId] 前面（顺便跟到它所在的文件夹）。
  /// 侧边栏和订阅管理页拖拽共用这一套。
  void moveBefore(int draggedId, int targetId) {
    if (draggedId == targetId) return;
    final dragged = byId(draggedId);
    final target = byId(targetId);
    if (dragged == null || target == null) return;

    final groupKey = target.folder ?? '';
    final siblings = [
      for (final f in state)
        if (f.id != draggedId && (f.folder ?? '') == groupKey) f.id,
    ];
    final at = siblings.indexOf(target.id);
    if (at < 0) return;
    siblings.insert(at, draggedId);

    final db = ref.read(dbProvider);
    if ((dragged.folder ?? '') != groupKey) {
      db.setFeedFolder(draggedId, target.folder);
    }
    db.reorderFeeds(siblings);
    reload();
  }

  /// 把订阅放进某个文件夹（null = 未分类），排在那一组的最后
  void moveToFolder(int feedId, String? folder) {
    final target = (folder == null || folder.isEmpty) ? null : folder;
    final feed = byId(feedId);
    if (feed == null || feed.folder == target) return;

    final db = ref.read(dbProvider);
    db.setFeedFolder(feedId, target);
    db.reorderFeeds([
      for (final f in state)
        if (f.id != feedId && (f.folder ?? '') == (target ?? '')) f.id,
      feedId,
    ]);
    reload();
  }
}

final feedsProvider = NotifierProvider<FeedsNotifier, List<Feed>>(
  FeedsNotifier.new,
);

// --------------------------------------------------------------- articles

class ArticlePage {
  const ArticlePage({
    required this.items,
    required this.total,
    required this.hasMore,
  });

  final List<Article> items;
  final int total;
  final bool hasMore;

  ArticlePage copyWith({List<Article>? items, int? total, bool? hasMore}) =>
      ArticlePage(
        items: items ?? this.items,
        total: total ?? this.total,
        hasMore: hasMore ?? this.hasMore,
      );
}

class ArticlesNotifier extends AsyncNotifier<ArticlePage> {
  static const pageSize = 60;

  /// 正在追加下一页时用来挡住重复请求
  bool _loadingMore = false;
  bool get loadingMore => _loadingMore;

  /// 用户手动标成「未读」的文章：只要它还待在视野里，自动「看过即已读」
  /// 就得绕开它，不然刚点完未读下一拍又被标回已读。
  final _keptUnread = <int>{};

  bool isKeptUnread(int id) => _keptUnread.contains(id);

  void keepUnread(int id) => _keptUnread.add(id);

  void releaseKeepUnread(int id) => _keptUnread.remove(id);

  @override
  Future<ArticlePage> build() async {
    _loadingMore = false;
    _keptUnread.clear();
    ref.onDispose(() => _countTimer?.cancel());
    final sel = ref.watch(selectionProvider);
    final q = ref.watch(searchProvider);
    final dateFilter = ref.watch(dateFilterProvider);
    final db = ref.watch(dbProvider);

    final page = db.articlesPage(
      feedId: sel.feedId,
      folder: sel.folder,
      unreadOnly: sel.filter == FeedFilter.unread,
      starredOnly: sel.filter == FeedFilter.starred,
      query: q,
      dateFrom: dateFilter.fromMillis,
      dateTo: dateFilter.toMillis,
      limit: pageSize,
      offset: 0,
    );
    final items = page.items;
    // 满一页就说明可能还有下一页；用 total 判断会被「读了但还留在列表里」的行带偏
    return ArticlePage(
      items: items,
      total: page.total,
      hasMore: items.length >= pageSize,
    );
  }

  /// 追加下一页（滚到底部附近时触发）
  Future<void> loadMore() async {
    final current = state.value;
    if (current == null || !current.hasMore || _loadingMore) return;

    _loadingMore = true;
    try {
      final sel = ref.read(selectionProvider);
      final q = ref.read(searchProvider);
      final dateFilter = ref.read(dateFilterProvider);
      final db = ref.read(dbProvider);
      // 「未读」视图里读过但还留在列表里的行不参与查询，翻页偏移要按未读数算
      final offset = sel.filter == FeedFilter.unread
          ? current.items.where((a) => !a.read).length
          : current.items.length;
      final next = db.articles(
        feedId: sel.feedId,
        folder: sel.folder,
        unreadOnly: sel.filter == FeedFilter.unread,
        starredOnly: sel.filter == FeedFilter.starred,
        query: q,
        dateFrom: dateFilter.fromMillis,
        dateTo: dateFilter.toMillis,
        limit: pageSize,
        offset: offset,
      );
      if (next.isEmpty) {
        state = AsyncValue.data(current.copyWith(hasMore: false));
        return;
      }
      final merged = [...current.items, ...next];
      state = AsyncValue.data(
        ArticlePage(
          items: merged,
          total: current.total,
          hasMore: next.length >= pageSize,
        ),
      );
    } finally {
      _loadingMore = false;
    }
  }

  /// 就地更新一篇文章（阅读页改了已读/收藏/译文模式，或列表翻译回来了），
  /// 不重查整页——重查会把刚点开的这篇从未读列表里抽走
  void applyUpdated(Article next) {
    final page = state.value;
    if (page == null) return;
    final index = page.items.indexWhere((a) => a.id == next.id);
    if (index < 0) return;
    final items = [...page.items];
    final before = items[index].read;
    items[index] = items[index].copyWith(
      read: next.read,
      starred: next.starred,
      viewMode: next.viewMode,
      titleTr: next.titleTr,
      snippet: next.snippet,
      snippetTr: next.snippetTr,
      feedBlocksJson: next.feedBlocksJson,
      webBlocksJson: next.webBlocksJson,
      contentSource: next.contentSource,
      wordCount: next.wordCount,
      fetchedAt: next.fetchedAt,
    );
    state = AsyncValue.data(
      page.copyWith(
        items: items,
        total: _unreadTotalAfter(page, before, next.read),
      ),
    );
    if (before != next.read) _scheduleCountSync();
  }

  /// 一次标多篇（浏览到即已读那种），只重建一次状态
  void applyReadMany(Iterable<int> ids, {bool read = true}) {
    final page = state.value;
    if (page == null) return;
    final targets = ids.toSet();
    if (targets.isEmpty) return;

    var changed = 0;
    final items = [
      for (final a in page.items)
        if (targets.contains(a.id) && a.read != read)
          () {
            changed++;
            return a.copyWith(read: read);
          }()
        else
          a,
    ];
    if (changed == 0) return;

    final unreadView = ref.read(selectionProvider).filter == FeedFilter.unread;
    final total = unreadView
        ? (page.total - changed).clamp(0, 1 << 30)
        : page.total;
    state = AsyncValue.data(page.copyWith(items: items, total: total));
    _scheduleCountSync();
  }

  /// 计数别自己加减：标完已读后隔一小会儿直接问数据库要准确值，
  /// 免得打开/悬停/批量标已读来回改数字时累计误差
  Timer? _countTimer;

  void _scheduleCountSync() {
    _countTimer?.cancel();
    _countTimer = Timer(const Duration(milliseconds: 250), _syncCounts);
  }

  void _syncCounts() {
    // provider 可能已经被销毁（比如切换了订阅时旧实例在收尾），先确认还活着
    if (!ref.mounted) return;
    final page = state.value;
    if (page == null) return;
    final sel = ref.read(selectionProvider);
    final q = ref.read(searchProvider);
    final dateFilter = ref.read(dateFilterProvider);
    final db = ref.read(dbProvider);
    final total = db.countArticles(
      feedId: sel.feedId,
      folder: sel.folder,
      unreadOnly: sel.filter == FeedFilter.unread,
      starredOnly: sel.filter == FeedFilter.starred,
      query: q,
      dateFrom: dateFilter.fromMillis,
      dateTo: dateFilter.toMillis,
    );
    ref.read(feedsProvider.notifier).reload();
    if (!ref.mounted) return;
    if (total != page.total) {
      state = AsyncValue.data(page.copyWith(total: total));
    }
  }

  /// 未读数跟着已读状态实时变（先乐观地减，随后由 [_scheduleCountSync] 校准）
  int _unreadTotalAfter(ArticlePage page, bool before, bool after) {
    if (before == after) return page.total;
    if (ref.read(selectionProvider).filter != FeedFilter.unread) {
      return page.total;
    }
    final next = page.total + (after ? -1 : 1);
    return next < 0 ? 0 : next;
  }

  /// 重新查询，但不切到 loading 状态——否则列表会先闪一下转圈
  Future<void> reload() async {
    final next = await AsyncValue.guard(build);
    state = next;
  }

  /// 标记已读只改内存里的那一行，不再整页重查。
  ///
  /// 「未读」视图里也不立刻把这一行抽走：用户刚点开文章，回头还想在列表里
  /// 找到它。读完的行只变灰，等下次刷新/切视图才真正消失。
  void applyRead(int id, {required bool read}) {
    final page = state.value;
    if (page == null) return;

    var before = false;
    var changed = false;
    final items = <Article>[];
    for (final a in page.items) {
      if (a.id == id && a.read != read) {
        before = a.read;
        items.add(a.copyWith(read: read));
        changed = true;
      } else {
        items.add(a);
      }
    }
    if (!changed) return;
    state = AsyncValue.data(
      page.copyWith(items: items, total: _unreadTotalAfter(page, before, read)),
    );
    _scheduleCountSync();
  }

  /// 全部标为已读后的即时反馈，同样不重查
  void applyAllRead() {
    final page = state.value;
    if (page == null) return;
    if (ref.read(selectionProvider).filter == FeedFilter.unread) {
      state = AsyncValue.data(
        page.copyWith(items: const [], total: 0, hasMore: false),
      );
      return;
    }
    state = AsyncValue.data(
      page.copyWith(
        items: [
          for (final a in page.items) a.read ? a : a.copyWith(read: true),
        ],
      ),
    );
  }
}

final articlesProvider = AsyncNotifierProvider<ArticlesNotifier, ArticlePage>(
  ArticlesNotifier.new,
);

/// 收藏总数。只有可见文章的收藏状态或列表条数变了才重查，
/// 别让侧栏每次重建都同步打一次数据库。
final starredCountProvider = Provider<int>((ref) {
  ref.watch(
    articlesProvider.select((s) {
      final items = s.asData?.value.items ?? const <Article>[];
      return Object.hash(items.length, items.where((a) => a.starred).length);
    }),
  );
  return ref.watch(dbProvider).countArticles(starredOnly: true);
});

/// 侧栏用的文件夹名列表：跟着订阅列表变化，而不是跟着每次文章状态变化
final folderNamesProvider = Provider<List<String>>((ref) {
  ref.watch(feedsProvider);
  return ref.watch(dbProvider).folderNames();
});

/// 递增信号：列表监听它就把搜索框打开（用于 `/` 快捷键）
class SearchFocusNotifier extends Notifier<int> {
  @override
  int build() => 0;
  void request() => state = state + 1;
}

final searchFocusRequestProvider = NotifierProvider<SearchFocusNotifier, int>(
  SearchFocusNotifier.new,
);

/// 搜索词，非空时列表走搜索
class SearchNotifier extends Notifier<String> {
  @override
  String build() => '';
  void set(String q) => state = q;
}

final searchProvider = NotifierProvider<SearchNotifier, String>(
  SearchNotifier.new,
);

// ------------------------------------------------------------------- sync

class SyncState {
  const SyncState({this.refreshing = false, this.quiet = false, this.message});

  final bool refreshing;

  /// 后台自动更新：界面不转圈、不弹提示。让「更新」这件事尽量看不见。
  final bool quiet;

  /// 只在真有事要说时才有值（新增了文章 / 失败）。
  final String? message;

  /// UI 上要不要显示进度动画
  bool get showProgress => refreshing && !quiet;
}

class SyncNotifier extends Notifier<SyncState> {
  @override
  SyncState build() => const SyncState();

  /// [reportFailure] 为 false 时不把「更新失败」弹给用户（首次进入应用时
  /// 网络多半还没热好，这时候弹红字只会碍事；源行上本来就有失败标记）。
  Future<void> refreshAll({
    bool quiet = false,
    bool reportFailure = true,
  }) async {
    if (state.refreshing) return;
    state = SyncState(refreshing: true, quiet: quiet);
    try {
      _finish(
        await ref.read(feedServiceProvider).refreshAll(),
        quiet: quiet,
        reportFailure: reportFailure,
      );
    } catch (e) {
      state = quiet || !reportFailure
          ? const SyncState()
          : SyncState(message: '更新失败：$e');
    }
  }

  /// 刷新当前选中的范围：单个订阅 / 某个文件夹 / 全部
  Future<void> refreshScope({
    int? feedId,
    String? folder,
    bool quiet = false,
  }) async {
    if (state.refreshing) return;
    final db = ref.read(dbProvider);
    final targets = switch ((feedId, folder)) {
      (final int id, _) => [if (db.feed(id) != null) db.feed(id)!],
      (_, final String f) => db.feeds().where((x) => x.folder == f).toList(),
      _ => db.feeds(),
    };
    if (targets.isEmpty) return;

    state = SyncState(refreshing: true, quiet: quiet);
    try {
      _finish(
        await ref.read(feedServiceProvider).refreshFeeds(targets),
        quiet: quiet,
      );
    } catch (e) {
      state = quiet ? const SyncState() : SyncState(message: '更新失败：$e');
    }
  }

  /// 只刷新传入的这几个源（定时更新用：每个订阅的间隔不同）
  Future<void> refreshFeeds(List<Feed> feeds, {bool quiet = false}) async {
    if (feeds.isEmpty || state.refreshing) return;
    state = SyncState(refreshing: true, quiet: quiet);
    try {
      _finish(
        await ref.read(feedServiceProvider).refreshFeeds(feeds),
        quiet: quiet,
      );
    } catch (e) {
      state = quiet ? const SyncState() : SyncState(message: '更新失败：$e');
    }
  }

  /// 新加的 RSSHub 订阅先落地、内容后台补：不占全局刷新状态，
  /// 失败了只把错误落在行上，不弹窗。
  Future<void> fillOne(Feed feed) async {
    try {
      final r = await ref.read(feedServiceProvider).refresh(feed);
      _finish([r], quiet: true);
    } catch (_) {
      ref.read(feedsProvider.notifier).reload();
      ref.read(articlesProvider.notifier).reload();
    }
  }

  /// RSSHub 拉不到时的提醒节流：半小时最多一次，别每轮后台刷新都弹
  static const _hubNoticeGap = Duration(minutes: 30);
  static DateTime? _lastHubNoticeAt;

  /// 后台刷新失败时，只在「确实是 RSSHub 的事」时小声说一句，而且节流。
  /// 普通订阅失败不在这提醒——行上本来就有警告图标，没必要打断。
  String? _hubFailureMessage(List<FeedRefreshResult> results) {
    final db = ref.read(dbProvider);
    var hubFailed = 0;
    for (final r in results) {
      if (r.ok) continue;
      if (db.feed(r.feedId)?.rsshubBase == null) continue;
      hubFailed++;
    }
    if (hubFailed == 0) return null;
    final now = DateTime.now();
    final last = _lastHubNoticeAt;
    if (last != null && now.difference(last) < _hubNoticeGap) return null;
    _lastHubNoticeAt = now;
    return 'RSSHub 有 $hubFailed 个订阅拉不到，可在 设置 → RSSHub 换实例';
  }

  void _finish(
    List<FeedRefreshResult> results, {
    bool quiet = false,
    bool reportFailure = true,
  }) {
    final added = results.fold<int>(0, (n, r) => n + r.added);
    final failed = results.where((r) => !r.ok).length;
    ref.read(feedsProvider.notifier).reload();
    // 就地重查，不切 loading：更新完列表不应该闪一下转圈
    ref.read(articlesProvider.notifier).reload();

    // 后台自动更新来了新文章：系统通知提示一次。
    // 手动刷新（下拉/按钮/快捷键）不提醒——用户就在界面前面，弹窗只会碍事。
    if (quiet && added > 0 && ref.read(notifyUpdatesProvider)) {
      final db = ref.read(dbProvider);
      unawaited(
        Notifications.showNewArticles(
          added: added,
          feeds: [
            for (final r in results)
              if (r.added > 0)
                if (db.feed(r.feedId) case final f?) f.title,
          ],
        ),
      );
    }

    // 新文章顺手把列表上的标题/摘要翻好（没开自动翻译时这里是空转）
    final fresh = [for (final r in results) ...r.addedIds];
    if (fresh.isNotEmpty) {
      unawaited(ref.read(listTranslatorProvider.notifier).translate(fresh));
    }

    if (quiet) {
      // 后台更新本来不吭声，只有 RSSHub 集体拉不到时才节流提醒一句
      state = SyncState(quiet: true, message: _hubFailureMessage(results));
      return;
    }
    // 没新文章不吭声，新增多少也不报不计——只有真出事了才打扰
    state = SyncState(
      message: failed > 0 && reportFailure ? '$failed 个源更新失败' : null,
    );
  }
}

final syncProvider = NotifierProvider<SyncNotifier, SyncState>(
  SyncNotifier.new,
);

// ---------------------------------------------------------------- AI 日报

/// AI 日报服务：和「AI 供应商」共用一套接口地址 / Key / 模型。
final aiDigestServiceProvider = Provider<AiDigestService>((ref) {
  final s = ref.watch(settingsProvider);
  final db = ref.watch(dbProvider);
  return AiDigestService.fromSettings(s, db: db);
});

/// AI 日报页面状态。
class AiDigestState {
  const AiDigestState({
    required this.date,
    this.loading = false,
    this.progress,
    this.error,
    this.result,
    this.articles = const [],
    this.newCount = 0,
    this.unreadOnly = false,
    this.qa = const [],
    this.asking = false,
    this.toolHint,
    this.qaError,
    this.latestResult,
    this.viewingLatest = false,
    this.latestLoading = false,
    this.latestError,
  });

  /// 当前看的日期（本地时区 00:00）
  final DateTime date;
  final bool loading;
  final DigestProgress? progress;
  final String? error;
  final DigestResult? result;

  /// 当天当前所有文章（用来列清单 / 算新文章）
  final List<DigestArticle> articles;

  /// 比当前日报更新的文章数（还没并入日报，页面上给「更新日报」提示）
  final int newCount;
  final bool unreadOnly;

  /// 当前日报的问答记录（切换日期或重新生成时清空）
  final List<DigestQaMessage> qa;
  final bool asking;
  final String? toolHint;
  final String? qaError;

  /// 「只看最新」的结果（只总结新加入的文章，不动全天日报）
  final DigestResult? latestResult;

  /// 当前是否在「只看最新」视图里
  final bool viewingLatest;
  final bool latestLoading;
  final String? latestError;

  static const Object _unset = Object();

  AiDigestState copyWith({
    DateTime? date,
    bool? loading,
    Object? progress = _unset,
    Object? error = _unset,
    Object? result = _unset,
    List<DigestArticle>? articles,
    int? newCount,
    bool? unreadOnly,
    List<DigestQaMessage>? qa,
    bool? asking,
    Object? toolHint = _unset,
    Object? qaError = _unset,
    Object? latestResult = _unset,
    bool? viewingLatest,
    bool? latestLoading,
    Object? latestError = _unset,
  }) => AiDigestState(
    date: date ?? this.date,
    loading: loading ?? this.loading,
    progress: identical(progress, _unset)
        ? this.progress
        : progress as DigestProgress?,
    error: identical(error, _unset) ? this.error : error as String?,
    result: identical(result, _unset) ? this.result : result as DigestResult?,
    articles: articles ?? this.articles,
    newCount: newCount ?? this.newCount,
    unreadOnly: unreadOnly ?? this.unreadOnly,
    qa: qa ?? this.qa,
    asking: asking ?? this.asking,
    toolHint: identical(toolHint, _unset)
        ? this.toolHint
        : toolHint as String?,
    qaError: identical(qaError, _unset) ? this.qaError : qaError as String?,
    latestResult: identical(latestResult, _unset)
        ? this.latestResult
        : latestResult as DigestResult?,
    viewingLatest: viewingLatest ?? this.viewingLatest,
    latestLoading: latestLoading ?? this.latestLoading,
    latestError: identical(latestError, _unset)
        ? this.latestError
        : latestError as String?,
  );
}

class AiDigestNotifier extends Notifier<AiDigestState> {
  int _seq = 0;
  bool _cancelled = false;
  String? _autoTriedDay;

  @override
  AiDigestState build() => AiDigestState(date: digestDayOf(DateTime.now()));

  AiDigestService get _service => ref.read(aiDigestServiceProvider);

  /// 只读缓存（不发任何网络请求）：打开页面、切日期、切「只看未读」时用。
  void restore() {
    final service = _service;
    final date = digestDayOf(state.date);
    final onlyUnread = state.unreadOnly;
    final result = service.loadCachedDigest(date, unreadOnly: onlyUnread);
    final articles = result == null
        ? const <DigestArticle>[]
        : service.collectArticles(date: date, unreadOnly: onlyUnread);
    final latestResult = (result == null || _countNew(result, articles) == 0)
        ? null
        : service.loadCachedLatest(
            date: date,
            base: result,
            unreadOnly: onlyUnread,
          );
    state = AiDigestState(
      date: date,
      unreadOnly: onlyUnread,
      result: result,
      articles: articles,
      newCount: _countNew(result, articles),
      qa: result == null ? const [] : service.loadQaHistory(result),
      latestResult: latestResult,
    );
  }

  /// 当前文章里有哪些不在这份日报里（新到的文章）
  static List<int> _newIds(
    DigestResult? result,
    List<DigestArticle> articles,
  ) {
    if (result == null) return const [];
    final known = result.articleIds.toSet();
    return [
      for (final a in articles)
        if (!known.contains(a.id)) a.id,
    ];
  }

  /// 当前文章里有多少篇不在这份日报里（新到的文章）
  static int _countNew(DigestResult? result, List<DigestArticle> articles) =>
      _newIds(result, articles).length;

  /// 刷新订阅后重新数一下有哪些新文章没并入当前日报（不发 AI 请求）。
  void refreshNewCount() {
    final result = state.result;
    if (result == null) return;
    final articles = _service.collectArticles(
      date: state.date,
      unreadOnly: state.unreadOnly,
    );
    final newIds = _newIds(result, articles);
    final newCount = newIds.length;
    // 新文章集合变了，之前生成的「只看最新」就过期了，收起来
    final latest = state.latestResult;
    final latestStale =
        latest != null &&
        (latest.articleIds.length != newIds.length ||
            !latest.articleIds.toSet().containsAll(newIds));
    if (newCount == state.newCount &&
        articles.length == state.articles.length &&
        !latestStale) {
      return;
    }
    state = state.copyWith(
      articles: articles,
      newCount: newCount,
      latestResult: latestStale ? null : latest,
      viewingLatest: latestStale ? false : state.viewingLatest,
      latestError: latestStale ? null : state.latestError,
    );
  }

  void setDate(DateTime date) {
    _seq++;
    _cancelled = true;
    state = AiDigestState(
      date: digestDayOf(date),
      unreadOnly: state.unreadOnly,
    );
    restore();
  }

  void setUnreadOnly(bool value) {
    if (state.unreadOnly == value) return;
    _seq++;
    _cancelled = true;
    state = AiDigestState(date: state.date, unreadOnly: value);
    restore();
  }

  /// 取消正在进行的生成。
  void cancel() {
    _cancelled = true;
  }

  /// 生成当前日期的日报：有缓存直接读，没有才请求 AI；`force` 强制重算。
  Future<void> generate({bool force = false}) async {
    if (state.loading) return;
    final service = _service;
    final date = digestDayOf(state.date);
    final onlyUnread = state.unreadOnly;
    final seq = ++_seq;
    _cancelled = false;
    state = AiDigestState(
      date: date,
      unreadOnly: onlyUnread,
      loading: true,
      progress: const DigestProgress(
        phase: 'batch',
        done: 0,
        total: 1,
        message: '正在准备…',
      ),
    );
    try {
      final result = await service.buildDay(
        date: date,
        unreadOnly: onlyUnread,
        force: force,
        isCancelled: () => _cancelled || seq != _seq,
        onProgress: (p) {
          if (seq != _seq) return;
          state = state.copyWith(loading: true, progress: p);
        },
      );
      if (seq != _seq) return;
      final articles = service.collectArticles(
        date: date,
        unreadOnly: onlyUnread,
      );
      // 主动「重新生成」= 新的一份日报，旧问答清掉；
      // 日常增量更新（新文章并进日报）保留问答记录。
      if (force) service.saveQaHistory(result, const []);
      state = AiDigestState(
        date: date,
        unreadOnly: onlyUnread,
        result: result,
        articles: articles,
        newCount: _countNew(result, articles),
        qa: force ? const [] : service.loadQaHistory(result),
      );
    } on DigestCancelledException {
      if (seq != _seq) return;
      state = AiDigestState(
        date: date,
        unreadOnly: onlyUnread,
        error: '已取消生成',
      );
    } catch (e) {
      if (seq != _seq) return;
      state = AiDigestState(
        date: date,
        unreadOnly: onlyUnread,
        error: '$e',
      );
    }
  }

  /// 「只看最新」：只总结日报生成之后新加入的文章，不修改全天日报。
  /// 已经生成过就直接展示缓存，否则请求 AI。
  Future<void> generateLatest() async {
    final base = state.result;
    if (base == null || state.loading || state.latestLoading) return;
    if (state.newCount == 0) return;
    final cached = _service.loadCachedLatest(
      date: state.date,
      base: base,
      unreadOnly: state.unreadOnly,
    );
    if (cached != null) {
      state = state.copyWith(
        latestResult: cached,
        viewingLatest: true,
        latestError: null,
      );
      return;
    }
    final service = _service;
    final date = digestDayOf(state.date);
    final onlyUnread = state.unreadOnly;
    final seq = ++_seq;
    _cancelled = false;
    state = state.copyWith(
      latestLoading: true,
      latestError: null,
      progress: const DigestProgress(
        phase: 'batch',
        done: 0,
        total: 1,
        message: '正在准备最新文章…',
      ),
    );
    try {
      final result = await service.buildLatest(
        date: date,
        base: base,
        unreadOnly: onlyUnread,
        isCancelled: () => _cancelled || seq != _seq,
        onProgress: (p) {
          if (seq != _seq) return;
          state = state.copyWith(progress: p);
        },
      );
      if (seq != _seq) return;
      state = state.copyWith(
        latestResult: result,
        viewingLatest: true,
        latestLoading: false,
        latestError: null,
        progress: null,
      );
    } on DigestCancelledException {
      if (seq != _seq) return;
      state = state.copyWith(
        latestLoading: false,
        latestError: '已取消生成',
        progress: null,
      );
    } catch (e) {
      if (seq != _seq) return;
      state = state.copyWith(
        latestLoading: false,
        latestError: '$e',
        progress: null,
      );
    }
  }

  /// 切到「只看最新」视图（已有缓存时）
  void showLatest() {
    if (state.latestResult == null) return;
    state = state.copyWith(viewingLatest: true);
  }

  /// 从「只看最新」切回全天日报
  void showAll() {
    if (!state.viewingLatest) return;
    state = state.copyWith(viewingLatest: false);
  }

  /// 基于当前日报提问（会带上工具调用，最多几步由服务决定）。
  Future<void> ask(String question) async {
    final q = question.trim();
    final result = state.result;
    if (q.isEmpty || state.asking || result == null) return;
    final service = _service;
    final history = state.qa;
    final pending = [
      ...state.qa,
      DigestQaMessage(role: 'user', content: q),
    ];
    state = state.copyWith(
      qa: pending,
      asking: true,
      toolHint: null,
      qaError: null,
    );
    try {
      final answer = await service.ask(
        digest: result,
        articles: state.articles,
        history: history,
        question: q,
        onTool: (msg) {
          state = state.copyWith(toolHint: msg);
        },
      );
      // 期间切换了日期 / 重新生成过，就把这次回答丢掉
      if (!identical(state.qa, pending)) return;
      final nextQa = [
        ...pending,
        DigestQaMessage(role: 'assistant', content: answer),
      ];
      state = state.copyWith(
        qa: nextQa,
        asking: false,
        toolHint: null,
        qaError: null,
      );
      // 问答历史跟这份日报绑定存起来，重新打开页面还能接着聊
      service.saveQaHistory(result, nextQa);
    } catch (e) {
      if (!identical(state.qa, pending)) return;
      state = state.copyWith(
        asking: false,
        toolHint: null,
        qaError: '$e',
      );
    }
  }

  /// 清空当前日报的问答记录（同时删掉缓存的问答历史）。
  void clearQa() {
    final result = state.result;
    if (result == null || state.asking) return;
    state = state.copyWith(
      qa: const [],
      toolHint: null,
      qaError: null,
    );
    _service.saveQaHistory(result, const []);
  }

  /// 自动生成：今天有文章、还没生成过、且开了「自动生成 AI 日报」。
  /// 每次启动最多尝试一天一次，失败不会每分钟反复烧额度。
  Future<void> autoGenerateToday() async {
    final today = digestDayOf(DateTime.now());
    final key = digestDateKey(today);
    if (_autoTriedDay == key) return;
    final service = _service;
    if (!service.configured) return;
    if (service.hasCachedDigest(today)) return;
    if (service.collectArticles(date: today).isEmpty) return;
    _autoTriedDay = key;
    if (state.loading) return;
    if (digestDateKey(state.date) != key) {
      try {
        await service.buildDay(date: today);
      } catch (_) {}
      return;
    }
    await generate();
  }
}

final aiDigestProvider =
    NotifierProvider<AiDigestNotifier, AiDigestState>(AiDigestNotifier.new);
