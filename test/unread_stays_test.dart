import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/state/providers.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  late Db db;
  late int articleId;

  setUp(() {
    db = Db.forTesting(sqlite3.openInMemory());
    final feedId = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(feedId, [
      ParsedItem(guid: 'g1', title: '第一篇', summaryHtml: '<p>aaa</p>'),
      ParsedItem(guid: 'g2', title: '第二篇', summaryHtml: '<p>bbb</p>'),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    articleId = db.articles().first.id;
  });

  tearDown(() => db.close());

  ProviderContainer make() {
    final container = ProviderContainer(overrides: [dbProvider.overrideWithValue(db)]);
    addTearDown(container.dispose);
    return container;
  }

  test('未读视图里点开文章标成已读：那一行不会立刻消失', () async {
    final container = make();
    container.read(selectionProvider.notifier).setFilter(FeedFilter.unread);
    final page = await container.read(articlesProvider.future);
    expect(page.items.length, 2);

    container.read(articlesProvider.notifier).applyRead(articleId, read: true);

    final after = container.read(articlesProvider).value!;
    expect(after.items.length, 2, reason: '刚点开就抽走，用户回头就找不到了');
    expect(after.items.firstWhere((a) => a.id == articleId).read, isTrue,
        reason: '行留下，但要显示成已读');
  });

  test('未读数实时跟着变了：打开减一，标回未读加一', () async {
    final container = make();
    container.read(selectionProvider.notifier).setFilter(FeedFilter.unread);
    final page = await container.read(articlesProvider.future);
    expect(page.total, 2);

    container.read(articlesProvider.notifier).applyRead(articleId, read: true);
    var after = container.read(articlesProvider).value!;
    expect(after.total, 1, reason: '打开一篇，未读数要立刻减一');
    expect(after.items.length, 2, reason: '行还留着');

    container.read(articlesProvider.notifier).applyRead(articleId, read: false);
    after = container.read(articlesProvider).value!;
    expect(after.total, 2, reason: '标回未读，数量加回来');
  });

  test('阅读页里改的状态就地更新，不触发重查', () async {
    final container = make();
    container.read(selectionProvider.notifier).setFilter(FeedFilter.unread);
    await container.read(articlesProvider.future);

    final article = db.article(articleId)!.copyWith(read: true, starred: true);
    container.read(articlesProvider.notifier).applyUpdated(article);

    final after = container.read(articlesProvider).value!;
    expect(after.items.length, 2);
    final row = after.items.firstWhere((a) => a.id == articleId);
    expect(row.read, isTrue);
    expect(row.starred, isTrue);
  });

  test('重新查询后，读过的那篇才从未读列表里消失', () async {
    final container = make();
    container.read(selectionProvider.notifier).setFilter(FeedFilter.unread);
    await container.read(articlesProvider.future);
    db.markRead(articleId, true);
    container.read(articlesProvider.notifier).applyRead(articleId, read: true);

    await container.read(articlesProvider.notifier).reload();
    final after = container.read(articlesProvider).value!;
    expect(after.items.length, 1);
    expect(after.items.single.id, isNot(articleId));
  });

  test('「全部标为已读」仍然立刻清空未读视图', () async {
    final container = make();
    container.read(selectionProvider.notifier).setFilter(FeedFilter.unread);
    await container.read(articlesProvider.future);

    container.read(articlesProvider.notifier).applyAllRead();
    expect(container.read(articlesProvider).value!.items, isEmpty);
  });
}
