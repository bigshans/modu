import '../data/models.dart';

/// 列表里的一行：要么是日期分组标题，要么是一篇文章
sealed class DayRow {
  const DayRow();
}

class DayHeaderRow extends DayRow {
  const DayHeaderRow(this.label, this.key);
  final String label;

  /// yyyy-mm-dd，用于 key/去重
  final String key;
}

class ArticleRow extends DayRow {
  const ArticleRow(this.article);
  final Article article;
}

/// 把按时间倒序的文章列表切成「日期标题 + 文章」的平铺序列。
///
/// 因为列表是分页懒加载的，这里每次都基于已加载的全部条目重算，
/// 跨页的同一天会自然合并成一组。
List<DayRow> buildDayRows(List<Article> articles, {DateTime? now}) {
  final today = _dateOnly(now ?? DateTime.now());
  final yesterday = today.subtract(const Duration(days: 1));

  final rows = <DayRow>[];
  String? currentKey;

  for (final a in articles) {
    final d = a.published;
    final key = dayKey(d);
    if (key != currentKey) {
      currentKey = key;
      final day = _dateOnly(d);
      rows.add(DayHeaderRow(
        day == today ? '今天' : (day == yesterday ? '昨天' : _dateLabel(d, today)),
        key,
      ));
    }
    rows.add(ArticleRow(a));
  }
  return rows;
}

String dayKey(DateTime d) => '${d.year}-${_two(d.month)}-${_two(d.day)}';

DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

String _dateLabel(DateTime d, DateTime today) =>
    d.year == today.year ? '${d.month}月${d.day}日' : '${d.year}年${d.month}月${d.day}日';

String _two(int n) => n.toString().padLeft(2, '0');
