import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../services/feed_identity.dart';
import '../services/lan_payload.dart';
import '../theme.dart';

/// 同步正文和收藏：和订阅同步分开的一页。
///
/// 正文逐源勾选；收藏是单独的开关（收藏的文章散在各个订阅里）。
/// 只列出本机已经订阅了的源：没有订阅就没有地方挂文章。
class LanContentPickPage extends StatefulWidget {
  const LanContentPickPage({
    super.key,
    required this.peerFeeds,
    required this.localFeeds,
    this.title = '同步正文和收藏',
    this.note,
  });

  final List<LanFeed> peerFeeds;
  final List<Feed> localFeeds;
  final String title;
  final String? note;

  @override
  State<LanContentPickPage> createState() => _LanContentPickPageState();
}

class _LanContentPickPageState extends State<LanContentPickPage> {
  late final List<_ContentRow> _rows = [
    for (final f in widget.peerFeeds)
      if (f.articles.isNotEmpty)
        if (matchFeed(widget.localFeeds, f.url) case final local?)
          _ContentRow(feed: f, local: local),
  ];

  late final Set<String> _content = {for (final r in _rows) r.feed.url};

  bool _starred = true;

  int get _articleCount => _rows.fold(0, (n, r) => n + r.feed.articles.length);

  void _selectAll(bool on) {
    setState(() {
      _content.clear();
      if (on) {
        for (final r in _rows) {
          _content.add(r.feed.url);
        }
      }
    });
  }

  void _confirm() {
    Navigator.pop(
      context,
      LanContentPick(contentUrls: {..._content}, starred: _starred),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final canConfirm = _rows.isNotEmpty && (_content.isNotEmpty || _starred);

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
          if (_rows.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
              child: Text(
                '对方的订阅本机都还没有，先同步订阅，文章才有地方落脚。',
                style: TextStyle(fontSize: 12, height: 1.6, color: p.muted),
              ),
            )
          else ...[
            Text(
              '可以带过来 $_articleCount 篇文章（${_rows.length} 个订阅）。'
              '正文只在本地为空时补，不会覆盖已经抓好的内容。',
              style: TextStyle(fontSize: 12, height: 1.6, color: p.muted),
            ),
            const SizedBox(height: 10),
            // 收藏独立于正文：只并集，不会把收藏取消掉
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              decoration: BoxDecoration(
                border: Border.all(color: p.border),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Checkbox(
                    value: _starred,
                    onChanged: (v) => setState(() => _starred = v ?? false),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  Expanded(
                    child: InkWell(
                      onTap: () => setState(() => _starred = !_starred),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('同步收藏', style: TextStyle(fontSize: 12.5, color: p.text)),
                            Text(
                              '收藏单独算：不管正文勾没勾都会合并，只加不减',
                              style: TextStyle(fontSize: 10.5, color: p.muted),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 12, 0, 2),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '带正文的订阅（已选 ${_content.length}）',
                      style: TextStyle(
                        fontSize: 11.5,
                        letterSpacing: 0.6,
                        fontWeight: FontWeight.w600,
                        color: p.muted,
                      ),
                    ),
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
            for (final r in _rows)
              _ContentTile(
                row: r,
                selected: _content.contains(r.feed.url),
                onChanged: (v) => setState(() {
                  if (v) {
                    _content.add(r.feed.url);
                  } else {
                    _content.remove(r.feed.url);
                  }
                }),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
              child: Text(
                '已读状态总是合并：任一端读过就算读过，不会把已读改回未读。',
                style: TextStyle(fontSize: 11, height: 1.5, color: p.muted),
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
                  _starred && _content.isEmpty ? '只合并收藏' : '正文 ${_content.length} 个',
                  style: TextStyle(fontSize: 12, color: p.muted),
                ),
              ),
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
              const SizedBox(width: 6),
              FilledButton(
                onPressed: canConfirm ? _confirm : null,
                child: const Text('合并选中的'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ContentRow {
  _ContentRow({required this.feed, required this.local});

  final LanFeed feed;
  final Feed local;
}

class _ContentTile extends StatelessWidget {
  const _ContentTile({
    required this.row,
    required this.selected,
    required this.onChanged,
  });

  final _ContentRow row;
  final bool selected;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final title = row.feed.entry.title.isEmpty ? row.feed.url : row.feed.entry.title;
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
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: p.text),
                  ),
                  Text(
                    [
                      '${row.feed.articles.length} 篇',
                      if (row.local.title != title) '本机叫「${row.local.title}」',
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: p.muted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text('正文', style: TextStyle(fontSize: 11, color: selected ? p.accent : p.muted)),
          ],
        ),
      ),
    );
  }
}
