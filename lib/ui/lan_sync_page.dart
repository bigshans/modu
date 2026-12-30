import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../data/db.dart';
import '../services/diag.dart';
import '../services/lan_payload.dart';
import '../services/lan_sync.dart';
import '../services/net.dart';
import '../state/providers.dart';
import '../theme.dart';
import 'format.dart';
import 'lan_content_page.dart';
import 'lan_peer_page.dart';
import 'lan_settings_page.dart';
import 'notice.dart';
import 'opml_actions.dart';
import 'qr_scan_page.dart';
import 'motion.dart';

void openLanSync(BuildContext context) {
  Navigator.of(
    context,
    rootNavigator: true,
  ).push(moduPageRoute(builder: (_) => const LanSyncPage()));
}

/// 局域网同步：一边分享二维码，一边扫码/粘地址导入
class LanSyncPage extends ConsumerStatefulWidget {
  const LanSyncPage({super.key, this.api});

  /// 测试用：换成假的网络层
  final LanSyncApi? api;

  @override
  ConsumerState<LanSyncPage> createState() => _LanSyncPageState();
}

class _LanSyncPageState extends ConsumerState<LanSyncPage> {
  LanSyncServer? _server;
  String? _url;
  String? _error;
  bool _starting = false;

  final _ctrl = TextEditingController();
  bool _importing = false;
  bool _picking = false;
  String? _importMessage;

  /// 连上来的设备（被扫码那端）：不自动弹窗，列在下方等用户自己点
  final _peers = <String, _PeerConnection>{};

  /// 每台设备最近一次连通性测试的结果 / 正在测的那些
  final _peerStatus = <String, ({bool ok, int ms})>{};
  final _pinging = <String>{};

  /// 巡检间隔：连不上就立刻移出列表
  static const _checkInterval = Duration(seconds: 5);
  Timer? _peerTimer;

  @override
  void initState() {
    super.initState();
    // 进页面就把分享服务跑起来，不用先点「生成二维码」
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _server == null) unawaited(_startShare());
    });
    // 连接是活的：定期测一遍，断开的那台自动消失
    _peerTimer = Timer.periodic(_checkInterval, (_) => _checkAllPeers());
  }

  @override
  void dispose() {
    _peerTimer?.cancel();
    // 离开页面就和对方说一声，别让人家挂着一条死连接
    final api = widget.api ?? const LanSyncApi();
    for (final peer in _peers.values) {
      final share = peer.shareUrl;
      if (share == null) continue;
      unawaited(api.disconnect(share).catchError((Object _) {}));
    }
    _server?.stop();
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _startShare() async {
    setState(() {
      _starting = true;
      _error = null;
    });
    try {
      final db = ref.read(dbProvider);
      // 没有订阅也照样起服务：对方至少能把清单递过来，本机挑完再看
      final server = LanSyncServer(
        db,
        onOffer: _onOffer,
        onDisconnect: _onDisconnect,
      );
      final url = await server.start();
      if (!mounted) {
        await server.stop();
        return;
      }
      setState(() {
        _server = server;
        _url = url;
        _starting = false;
      });
    } catch (e) {
      setState(() {
        _starting = false;
        _error = '启动失败：$e';
      });
    }
  }

  Future<void> _stopShare() async {
    await _server?.stop();
    if (!mounted) return;
    setState(() {
      _server = null;
      _url = null;
      _peers.clear();
      _peerStatus.clear();
    });
  }

  /// 对方连上来了（把它的清单递过来）：只记下来，列在设备列表里等用户点
  void _onOffer(LanOffer offer) {
    if (!mounted) return;
    showNotice(
      context,
      '${offer.address} 连上来了（${offer.feeds.length} 个订阅'
      '${offer.articleCount > 0 ? '、${offer.articleCount} 篇文章' : ''}）',
      duration: const Duration(seconds: 2),
    );
    setState(() {
      _peers[offer.address] = _PeerConnection(
        address: offer.address,
        feeds: offer.feeds,
        at: DateTime.now(),
        shareUrl: offer.shareUrl,
        settings: offer.settings,
      );
    });
    unawaited(_testPeer(_peers[offer.address]!));
  }

  @visibleForTesting
  void debugOffer(LanOffer offer) => _onOffer(offer);

  /// 测试用：立刻跑一轮巡检（定时器在 widget 测试里是真实时间，不好等）
  @visibleForTesting
  void debugCheckPeers() => _checkAllPeers();

  /// 测一台设备通不通。连不上就立刻从列表里摘掉——不展示已死的连接。
  Future<void> _testPeer(_PeerConnection peer, {bool auto = false}) async {
    final share = peer.shareUrl;
    if (share == null || _pinging.contains(peer.address)) return;
    if (auto && _picking) return; // 正在挑的时候别插一脚
    setState(() => _pinging.add(peer.address));
    final r = await (widget.api ?? const LanSyncApi()).ping(share);
    if (!mounted) return;

    setState(() {
      _pinging.remove(peer.address);
      if (r.ok) {
        _peerStatus[peer.address] = r;
      } else {
        _peers.remove(peer.address);
        _peerStatus.remove(peer.address);
        _importMessage = '${peer.address} 连不上，已从列表移除';
      }
    });
  }

  /// 定时巡检：所有设备都测一遍
  void _checkAllPeers() {
    if (!mounted || _peers.isEmpty) return;
    for (final peer in _peers.values.toList(growable: false)) {
      unawaited(_testPeer(peer, auto: true));
    }
  }

  /// 点某台设备：看它的订阅、挑要收的
  Future<void> _pickFromDevice(_PeerConnection peer) async {
    if (_picking) return;
    await _pickFeeds(
      peer.feeds,
      title: '来自 ${peer.address} 的订阅',
      note: '对方连上了你的分享地址；勾要收下的，收下后不会回写对方。',
    );
  }

  /// 设置单独一页：按项勾选采用对方的设置
  Future<void> _pickSettingsFromDevice(_PeerConnection peer) async {
    if (_picking || peer.settings.isEmpty) return;
    final db = ref.read(dbProvider);
    setState(() => _picking = true);
    Map<String, String>? picked;
    try {
      picked = await Navigator.of(context).push<Map<String, String>>(
        moduPageRoute(
          builder: (_) => LanSettingsPickPage(
            peerSettings: peer.settings,
            localSettings: lanSyncableSettings(db.allSettings()),
            note: '对方（${peer.address}）分享过来的设置。',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _picking = false);
    }
    if (!mounted || picked == null) return;

    final api = widget.api ?? const LanSyncApi();
    final changed = api.applySettings(db, picked);
    _refreshSyncedSettings(db);
    if (!mounted) return;
    setState(() {
      _importMessage = changed == 0 ? '选中的设置本机已经一致' : '已采用对方 $changed 项设置';
    });
  }

  /// 设置写库后让各个 provider 和网络层重新读一遍
  void _refreshSyncedSettings(Db db) {
    Net.setProxy(db.setting('proxy'));
    ref.invalidate(settingsProvider);
    ref.invalidate(proxyProvider);
    ref.invalidate(themeModeProvider);
    ref.invalidate(accentColorProvider);
    ref.invalidate(readerFontProvider);
    ref.invalidate(readerFontFamilyProvider);
    ref.invalidate(readerFontScaleProvider);
    ref.invalidate(readerWidthProvider);
    ref.invalidate(fetchPolicyProvider);
    ref.invalidate(refreshIntervalProvider);
    ref.invalidate(autoReadOnViewProvider);
    ref.invalidate(notifyUpdatesProvider);
    ref.invalidate(closeToTrayProvider);
    ref.invalidate(rssHubConfigProvider);
  }

  /// 正文 / 收藏是单独的一页
  Future<void> _pickContentFromDevice(_PeerConnection peer) async {
    if (_picking || peer.articleCount == 0) return;
    await _pickContent(
      peer.feeds,
      title: '来自 ${peer.address} 的正文和收藏',
      note: '只列出本机已经订阅的源；正文逐源勾选，收藏单独一个开关。',
    );
  }

  void _onDisconnect(String address) {
    if (!mounted) return;
    setState(() => _peers.remove(address));
  }

  /// 关掉一台设备：通知对方也去掉，然后从本机列表里删掉
  void _dropPeer(_PeerConnection peer) {
    setState(() {
      _peers.remove(peer.address);
      _peerStatus.remove(peer.address);
    });
    final share = peer.shareUrl;
    if (share == null) return;
    final api = widget.api ?? const LanSyncApi();
    unawaited(
      api.disconnect(share).catchError((Object e) {
        Diag.log('[lan] 通知对方断开失败：$e');
      }),
    );
  }

  void _dropAllPeers() {
    final peers = _peers.values.toList(growable: false);
    for (final peer in peers) {
      _dropPeer(peer);
    }
  }

  /// 弹出订阅挑选页 → 把选中的订阅写进本机
  Future<void> _pickFeeds(
    List<LanFeed> feeds, {
    required String title,
    String? note,
  }) async {
    final db = ref.read(dbProvider);
    setState(() => _picking = true);
    List<LanFeed>? picked;
    try {
      picked = await Navigator.of(context).push<List<LanFeed>>(
        moduPageRoute(
          builder: (_) => LanPeerPickPage(
            peerFeeds: feeds,
            localFeeds: db.feeds(),
            title: title,
            note: note,
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _picking = false);
    }
    if (!mounted || picked == null || picked.isEmpty) return;

    final result = (widget.api ?? const LanSyncApi()).applySubscriptions(
      db,
      picked,
    );
    ref.read(feedsProvider.notifier).reload();
    ref.read(articlesProvider.notifier).reload();
    if (result.added > 0) {
      unawaited(ref.read(syncProvider.notifier).refreshScope(quiet: true));
    }
    if (!mounted) return;
    setState(() {
      _importMessage = result.added == 0 && result.updated == 0
          ? '选中的订阅都已经有了'
          : '收下 ${result.added} 个订阅'
                '${result.updated > 0 ? '，更新了 ${result.updated} 个' : ''}'
                '${result.added > 0 ? '，正在后台更新…' : ''}';
    });
  }

  /// 弹出内容页 → 合并正文 / 已读 / 收藏
  Future<void> _pickContent(
    List<LanFeed> feeds, {
    required String title,
    String? note,
  }) async {
    final db = ref.read(dbProvider);
    setState(() => _picking = true);
    LanContentPick? picked;
    try {
      picked = await Navigator.of(context).push<LanContentPick>(
        moduPageRoute(
          builder: (_) => LanContentPickPage(
            peerFeeds: feeds,
            localFeeds: db.feeds(),
            title: title,
            note: note,
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _picking = false);
    }
    if (!mounted || picked == null) return;

    final r = (widget.api ?? const LanSyncApi()).applyContent(
      db,
      feeds,
      picked,
    );
    ref.read(articlesProvider.notifier).reload();
    if (!mounted) return;
    setState(() {
      _importMessage = r.added == 0 && r.updated == 0
          ? '没有新的正文或收藏'
          : '${r.added > 0 ? '收下 ${r.added} 篇文章' : ''}'
                '${r.added > 0 && r.updated > 0 ? '，' : ''}'
                '${r.updated > 0 ? '合并了 ${r.updated} 篇的状态' : ''}';
    });
  }

  /// 连上对方 → 看它有什么 → 挑要的收下；同时把自己的清单递过去，让对方也挑
  Future<void> _importFrom(String raw) async {
    final input = raw.trim();
    if (input.isEmpty) return;

    setState(() {
      _importing = true;
      _importMessage = null;
    });

    final db = ref.read(dbProvider);
    final api = widget.api ?? const LanSyncApi();
    final LanBundle bundle;
    try {
      bundle = await api.fetchBundle(input);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _importing = false;
        _importMessage = '连接失败：$e';
      });
      return;
    }
    // 把自己的清单递过去，对方那边会列出一台设备；失败不影响本机收
    unawaited(
      api.offer(input, db, shareUrl: _url).catchError((Object e) {
        Diag.log('[lan] 递清单给对方失败：$e');
      }),
    );

    if (!mounted) return;
    setState(() {
      _importing = false;
      // 本机这边也把这台设备记下来：两边都有一份，谁都能关
      final uri = Uri.tryParse(LanSyncServer.normalizeUrl(input));
      final address = uri?.host ?? input;
      _peers[address] = _PeerConnection(
        address: address,
        feeds: bundle.feeds,
        at: DateTime.now(),
        shareUrl: LanSyncServer.normalizeUrl(input),
        settings: bundle.settings,
      );
    });
    final peer = _peers.values.firstWhere(
      (x) => x.shareUrl == LanSyncServer.normalizeUrl(input),
      orElse: () => _peers.values.last,
    );
    unawaited(_testPeer(peer));
    // 扫码/连上就顺手把挑选页弹出来：连上就是为了挑东西，
    // 设备照样留在下面的「已连接设备」里，页面上随时能再点。
    setState(() {
      _importMessage = '已连上 ${peer.address}（${bundle.feeds.length} 个订阅）';
    });
    await _pickFromDevice(peer);
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    return Scaffold(
      backgroundColor: p.bg,
      appBar: AppBar(
        backgroundColor: p.bg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: const Text(
          '局域网同步',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 40),
        children: [
          _section(p, '分享本机订阅'),
          Text(
            '进入这个页面就会启动同步服务。另一台设备扫码或输入地址连上来后，'
            '会出现在下面的「已连接设备」里，双方都能挑、都能关。'
            '可以同步订阅、文章正文、已读状态、收藏和设置；译文不会同步（换台设备重翻更靠谱）。',
            style: TextStyle(fontSize: 12, height: 1.7, color: p.muted),
          ),
          const SizedBox(height: 14),
          if (_url == null)
            Row(
              children: [
                FilledButton.tonalIcon(
                  onPressed: _starting ? null : _startShare,
                  icon: _starting
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.qr_code_2_rounded, size: 18),
                  label: Text(_starting ? '正在启动…' : '重新开启同步服务'),
                ),
              ],
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _devicesSection(context, p),
                const SizedBox(height: 16),
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: p.border),
                    ),
                    child: QrImageView(
                      data: _url!,
                      size: 220,
                      backgroundColor: Colors.white,
                      // 二维码容错调低一点，图案更干净
                      errorCorrectionLevel: QrErrorCorrectLevel.M,
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Center(
                  child: SelectableText(
                    _url!,
                    style: TextStyle(fontSize: 12.5, color: p.text),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    TextButton.icon(
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: _url!));
                        showNotice(
                          context,
                          '地址已复制',
                          duration: const Duration(seconds: 2),
                        );
                      },
                      icon: const Icon(Icons.copy_rounded, size: 16),
                      label: const Text(
                        '复制地址',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _stopShare,
                      icon: const Icon(Icons.stop_rounded, size: 16),
                      label: const Text('停止', style: TextStyle(fontSize: 12.5)),
                    ),
                  ],
                ),
              ],
            ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: TextStyle(fontSize: 12, color: p.accent)),
          ],
          if (qrScanSupported) ...[
            const SizedBox(height: 18),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                onPressed: _importing
                    ? null
                    : () async {
                        final code = await scanQrCode(context);
                        if (code != null && mounted) await _importFrom(code);
                      },
                icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                label: const Text('扫码导入'),
              ),
            ),
          ],

          const SizedBox(height: 30),
          _section(p, '从另一台设备导入'),
          Text(
            '把分享端显示的地址粘进来。连上后会直接弹出订阅挑选页；正文和收藏在设备行上的「内容」里同步，设置点「设置」按项挑。'
            '同时你的清单也会递过去，让对方在那边挑。'
            '也可以直接用「导出 OPML」把文件拷过来（只有订阅，没有文章）。',
            style: TextStyle(fontSize: 12, height: 1.7, color: p.muted),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _ctrl,
            enabled: !_importing,
            style: const TextStyle(fontSize: 13.5),
            decoration: const InputDecoration(
              hintText: 'http://192.168.x.x:端口/口令',
              isDense: true,
            ),
            onSubmitted: (v) => _importFrom(v),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              FilledButton.icon(
                onPressed: _importing ? null : () => _importFrom(_ctrl.text),
                icon: _importing
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.link_rounded, size: 17),
                label: Text(_importing ? '连接中…' : '连接并挑选'),
              ),
              const SizedBox(width: 10),
              TextButton.icon(
                onPressed: () => importOpml(
                  ref,
                  messenger: ScaffoldMessenger.maybeOf(context),
                ),
                icon: const Icon(Icons.file_open_outlined, size: 16),
                label: const Text(
                  '选择 OPML 文件',
                  style: TextStyle(fontSize: 12.5),
                ),
              ),
            ],
          ),
          if (_importMessage != null) ...[
            const SizedBox(height: 12),
            Text(
              _importMessage!,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.6,
                color: _importMessage!.startsWith('导入失败') ? p.accent : p.text,
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 设备区：二维码上面一块，手机上也一眼能看到
  Widget _devicesSection(BuildContext context, AppPalette p) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              '已连接设备 · ${_peers.length}',
              style: TextStyle(
                fontSize: 11.5,
                letterSpacing: 0.8,
                fontWeight: FontWeight.w600,
                color: p.muted,
              ),
            ),
            const Spacer(),
            if (_peers.isNotEmpty)
              TextButton(
                onPressed: _dropAllPeers,
                child: const Text('全部关闭', style: TextStyle(fontSize: 12)),
              ),
          ],
        ),
        if (_peers.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 2, 2, 6),
            child: Text(
              '还没有设备连上来。对方扫码或输入地址后会出现在这里。',
              style: TextStyle(fontSize: 11, height: 1.5, color: p.muted),
            ),
          )
        else ...[
          for (final peer in _peers.values) _peerRow(context, p, peer),
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 4, 2, 0),
            child: Text(
              '「订阅」挑订阅，「内容」同步正文和收藏，「设置」按项采用对方设置；不想理就关掉，对方那边也会消失。',
              style: TextStyle(fontSize: 11, height: 1.5, color: p.muted),
            ),
          ),
        ],
      ],
    );
  }

  Widget _peerRow(BuildContext context, AppPalette p, _PeerConnection peer) {
    final status = _peerStatus[peer.address];
    final testing = _pinging.contains(peer.address);
    final statusText = peer.shareUrl == null
        ? null
        : testing
        ? '测试中…'
        : status == null
        ? null
        : '✓ ${status.ms}ms';

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          hoverColor: p.surfaceAlt.withValues(alpha: 0.5),
          onTap: _picking ? null : () => _pickFromDevice(peer),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 6, 0, 6),
            child: Row(
              children: [
                Icon(Icons.devices_other_rounded, size: 16, color: p.muted),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        peer.address,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 13, color: p.text),
                      ),
                      Text(
                        [
                          '${peer.feeds.length} 个订阅'
                              '${peer.articleCount > 0 ? ' · ${peer.articleCount} 篇' : ''}'
                              '${peer.settings.isNotEmpty ? ' · ${peer.settings.length} 项设置' : ''}',
                          relativeTime(peer.at),
                          ?statusText,
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: p.muted),
                      ),
                    ],
                  ),
                ),
                if (peer.shareUrl != null)
                  IconButton(
                    tooltip: '测试连通性',
                    onPressed: testing ? null : () => _testPeer(peer),
                    visualDensity: VisualDensity.compact,
                    iconSize: 15,
                    icon: Icon(
                      Icons.network_ping_rounded,
                      size: 15,
                      color: p.muted,
                    ),
                  ),
                TextButton(
                  onPressed: _picking ? null : () => _pickFromDevice(peer),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: const Text('订阅', style: TextStyle(fontSize: 12.5)),
                ),
                if (peer.articleCount > 0)
                  TextButton(
                    onPressed: _picking
                        ? null
                        : () => _pickContentFromDevice(peer),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: const Text('内容', style: TextStyle(fontSize: 12.5)),
                  ),
                if (peer.settings.isNotEmpty)
                  TextButton(
                    onPressed: _picking
                        ? null
                        : () => _pickSettingsFromDevice(peer),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    child: const Text('设置', style: TextStyle(fontSize: 12.5)),
                  ),
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => _dropPeer(peer),
                  visualDensity: VisualDensity.compact,
                  iconSize: 15,
                  icon: Icon(Icons.close_rounded, size: 15, color: p.muted),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _section(AppPalette p, String title) => Padding(
    padding: const EdgeInsets.fromLTRB(0, 18, 0, 8),
    child: Text(
      title,
      style: TextStyle(
        fontSize: 11.5,
        letterSpacing: 0.8,
        fontWeight: FontWeight.w600,
        color: p.muted,
      ),
    ),
  );
}

/// 连上来的一台设备
class _PeerConnection {
  const _PeerConnection({
    required this.address,
    required this.feeds,
    required this.at,
    this.shareUrl,
    this.settings = const {},
  });

  final String address;
  final List<LanFeed> feeds;
  final DateTime at;

  /// 对方分享过来的设置项
  final Map<String, String> settings;

  int get articleCount => feeds.fold(0, (n, f) => n + f.articles.length);

  /// 对方的分享地址（知道才能反过来通知断开）
  final String? shareUrl;
}
