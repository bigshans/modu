import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/models.dart';
import 'package:modu/ui/date_grouping.dart';

Article art(int id, DateTime published) => Article(
      id: id,
      feedId: 1,
      guid: 'g$id',
      title: 't$id',
      createdAt: published.millisecondsSinceEpoch,
      read: false,
      starred: false,
      publishedAt: published.millisecondsSinceEpoch,
    );

void main() {
  final now = DateTime(2026, 12, 6, 20, 0);

  test('同一天合成一组，跨天开新组', () {
    final rows = buildDayRows([
      art(1, DateTime(2026, 12, 6, 18)),
      art(2, DateTime(2026, 12, 6, 9)),
      art(3, DateTime(2026, 12, 5, 23)),
      art(4, DateTime(2026, 12, 5, 1)),
      art(5, DateTime(2026, 12, 1, 12)),
    ], now: now);

    final headers = rows.whereType<DayHeaderRow>().map((r) => r.label).toList();
    expect(headers, ['今天', '昨天', '12月1日']);
    expect(rows.whereType<ArticleRow>(), hasLength(5));
  });

  test('没有文章就没有标题行', () {
    expect(buildDayRows(const [], now: now), isEmpty);
  });

  test('跨年显示年份', () {
    final rows = buildDayRows([art(1, DateTime(2025, 12, 30, 10))], now: now);
    expect(rows.whereType<DayHeaderRow>().single.label, '2025年12月30日');
  });

  test('明天（时区/时钟偏差）也算独立一组，不会并进今天', () {
    final rows = buildDayRows([
      art(1, DateTime(2026, 12, 7, 1)),
      art(2, DateTime(2026, 12, 6, 1)),
    ], now: now);
    final headers = rows.whereType<DayHeaderRow>().toList();
    expect(headers, hasLength(2));
    expect(headers.first.label, '12月7日');
    expect(headers.last.label, '今天');
  });

  test('每组的 key 稳定，可用于 widget key', () {
    final rows = buildDayRows([art(1, DateTime(2026, 12, 6, 18))], now: now);
    expect(rows.whereType<DayHeaderRow>().single.key, '2026-12-06');
  });
}
