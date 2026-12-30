import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../services/feed_identity.dart';
import '../services/lan_payload.dart';
import '../services/opml.dart';
import '../theme.dart';

/// 连上之后挑对方的订阅：只挑「要收下的」，不负责「推」，推送由对方那边挑。
///
/// 正文和收藏不在这里：那是另一件事，放在 [LanContentPickPage] 里。
class LanPeerPickPage extends StatefulWidget {
  const LanPeerPickPage({
    super.key,
    required this.peerFeeds,
    required this.localFeeds,
    this.title = '挑选订阅',
    this.note,
  });

  final List<LanFeed> peerFeeds;
  final List<Feed> localFeeds;
  final String title;

  /// 顶部补充说明（比如「对方发来的订阅」）
  final String? note;

  @override
  State<LanPeerPickPage> createState() => _LanPeerPickPageState();
}

class _LanPeerPickPageState extends State<LanPeerPickPage> {
  final _search = TextEditingController();
  late final List<IncomingRow> _rows = [
    for (final f in widget.peerFeeds) IncomingRow(feed: f, local: _localOf(f.url)),
  ];

  late final Set<String> _picked = {
    for (final r in _rows)
      if (r.isNew || r.isNewer) r.entry.xmlUrl,
  };

  String _query = '';

  Feed? _localOf(String url) => matchFeed(widget.localFeeds, url);

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<IncomingRow> get _visible {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _rows;
    return _rows
        .where(
          (r) =>
              r.entry.title.toLowerCase().contains(q) ||
              r.entry.xmlUrl.toLowerCase().contains(q) ||
              (r.entry.folder ?? '').toLowerCase().contains(q),
        )
        .toList(growable: false);
  }

  void _selectAll(bool on) {
    setState(() {
      _picked.clear();
      if (on) {
        for (final r in _rows) {
          _picked.add(r.entry.xmlUrl);
        }
      }
    });
  }

  void _selectChanged() {
    setState(() {
      _picked
        ..clear()
        ..addAll([
          for (final r in _rows)
            if (r.isNew || r.isNewer) r.entry.xmlUrl,
        ]);
    });
  }

  void _confirm() {
    Navigator.pop(context, [
      for (final r in _rows)
        if (_picked.contains(r.entry.xmlUrl)) r.feed,
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final newCount = _rows.where((r) => r.isNew).length;
    final newerCount = _rows.where((r) => r.isNewer).length;
    final visible = _visible;
    final allSynced = _rows.every((r) => !r.isNew && !r.isNewer);

    return Scaffold(
      backgroundColor: p.bg,
      appBar: AppBar(
        backgroundColor: p.bg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: Text(widget.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          if (widget.note != null) ...[
            Text(widget.note!, style: TextStyle(fontSize: 12, color: p.muted)),
            const SizedBox(height: 4),
          ],
          Text(
            '对方 ${widget.peerFeeds.length} 个订阅'
            '${newCount > 0 ? '，其中 $newCount 个是新的' : ''}'
            '${newerCount > 0 ? '，$newerCount 个对方改得更晚' : ''}。',
            style: TextStyle(fontSize: 12, height: 1.6, color: p.muted),
          ),
          if (allSynced) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                border: Border.all(color: p.border),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(Icons.check_circle_outline_rounded, size: 15, color: p.muted),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '对方的订阅本机都有了，没有需要导入的',
                      style: TextStyle(fontSize: 12, height: 1.5, color: p.muted),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          TextField(
            controller: _search,
            style: const TextStyle(fontSize: 13),
            onChanged: (v) => setState(() => _query = v),
            decoration: const InputDecoration(
              hintText: '搜索标题 / 地址 / 文件夹',
              isDense: true,
              prefixIcon: Icon(Icons.search_rounded, size: 18),
              contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 14, 0, 2),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '收下哪些（已选 ${_picked.length}）',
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
          if (widget.peerFeeds.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
              child: Text('对方还没有订阅', style: TextStyle(fontSize: 12, color: p.muted)),
            )
          else if (visible.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
              child: Text('没有匹配的订阅', style: TextStyle(fontSize: 12, color: p.muted)),
            )
          else
            for (final r in visible)
              IncomingTile(
                row: r,
                selected: _picked.contains(r.entry.xmlUrl),
                onChanged: (v) => setState(() {
                  if (v) {
                    _picked.add(r.entry.xmlUrl);
                  } else {
                    _picked.remove(r.entry.xmlUrl);
                  }
                }),
              ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '导入 ${_picked.length} 个',
                  style: TextStyle(fontSize: 12, color: p.muted),
                ),
              ),
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
              const SizedBox(width: 6),
              FilledButton(
                onPressed: _picked.isEmpty ? null : _confirm,
                child: const Text('收下选中的'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 对方清单里的一条：本地有没有、要不要覆盖
class IncomingRow {
  IncomingRow({required this.feed, this.local});

  final LanFeed feed;
  final Feed? local;

  OpmlEntry get entry => feed.entry;
  int get articleCount => feed.articles.length;

  bool get isNew => local == null;

  /// 对方那次改动比本机新 → 勾上会覆盖本机标题/文件夹
  bool get isNewer {
    final l = local;
    if (l == null) return false;
    final remote = entry.updatedAt;
    return remote != null && remote > (l.updatedAt ?? l.addedAt);
  }
}

class IncomingTile extends StatelessWidget {
  const IncomingTile({
    super.key,
    required this.row,
    required this.selected,
    required this.onChanged,
  });

  final IncomingRow row;
  final bool selected;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final badge = row.isNew
        ? (label: '新', color: p.accent)
        : row.isNewer
            ? (label: '对方更新', color: p.accent)
            : (label: '已订阅', color: p.muted);
    return InkWell(
      onTap: () => onChanged(!selected),
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
        child: Row(
          children: [
            Checkbox(
              value: selected,
              onChanged: (v) => onChanged(v ?? false),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            const SizedBox(width: 2),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    row.entry.title.isEmpty ? row.entry.xmlUrl : row.entry.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: p.text),
                  ),
                  Text(
                    [
                      if ((row.entry.folder ?? '').isNotEmpty) row.entry.folder!,
                      Uri.tryParse(row.entry.xmlUrl)?.host ?? row.entry.xmlUrl,
                      if (row.articleCount > 0) '${row.articleCount} 篇',
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: p.muted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(badge.label, style: TextStyle(fontSize: 11, color: badge.color)),
          ],
        ),
      ),
    );
  }
}
