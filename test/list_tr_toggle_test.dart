import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('译文只影响被翻译的那一条，其它条目保持原文', () {
    final db = Db.forTesting(sqlite3.openInMemory());
    final f = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(f, [
      ParsedItem(guid: 'a', title: 'Translated One', summaryHtml: '<p>aaa</p>'),
      ParsedItem(guid: 'b', title: 'Untouched Two', summaryHtml: '<p>bbb</p>'),
    ], now: () => DateTime.now().millisecondsSinceEpoch);

    final first = db.articles().firstWhere((a) => a.title == 'Translated One');
    db.saveTitleTranslation(first.id, '已翻译的一条');
    db.setViewMode(first.id, 'translated'); // 这篇在看译文

    final rows = db.articles();
    final t = rows.firstWhere((a) => a.title == 'Translated One');
    final u = rows.firstWhere((a) => a.title == 'Untouched Two');
    expect(t.titleTr, '已翻译的一条');
    expect(t.displayTitle, '已翻译的一条');
    expect(u.titleTr, isNull, reason: '别的条目不能被带上译文');
    expect(u.displayTitle, 'Untouched Two');
    db.close();
  });

  test('列表项带着所属订阅的翻译显示方式', () {
    final db = Db.forTesting(sqlite3.openInMemory());
    final a = db.addFeed(url: 'https://a.com/f', title: 'A');
    final b = db.addFeed(url: 'https://b.com/f', title: 'B');
    db.updateFeed(a, url: 'https://a.com/f', title: 'A', translateMode: 'off');
    db.updateFeed(b, url: 'https://b.com/f', title: 'B', translateMode: 'bilingual');
    db.insertArticles(a, [ParsedItem(guid: '1', title: 'a1', summaryHtml: '<p>x</p>')],
        now: () => DateTime.now().millisecondsSinceEpoch);
    db.insertArticles(b, [ParsedItem(guid: '2', title: 'b1', summaryHtml: '<p>y</p>')],
        now: () => DateTime.now().millisecondsSinceEpoch);

    final rows = db.articles();
    expect(rows.firstWhere((r) => r.feedTitle == 'A').feedTranslateMode, 'off');
    expect(rows.firstWhere((r) => r.feedTitle == 'B').feedTranslateMode, 'bilingual');
    db.close();
  });

  test('清理译文后列表不再有译文可显示', () {
    final db = Db.forTesting(sqlite3.openInMemory());
    final f = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(f, [ParsedItem(guid: 'g', title: 'T', summaryHtml: '<p>z</p>')],
        now: () => DateTime.now().millisecondsSinceEpoch);
    final id = db.articles().first.id;
    db.saveTitleTranslation(id, '译文标题');
    expect(db.article(id)!.titleTr, '译文标题');

    db.clearTranslations(id, 'zh-CN');
    expect(db.article(id)!.titleTr, isNull);
    db.close();
  });
}
