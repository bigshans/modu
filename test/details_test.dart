import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/details_markup.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/models.dart';
import 'package:modu/data/readability.dart';
import 'package:modu/services/translation.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/reader_controller.dart';
import 'package:modu/ui/reader_view.dart';
import 'package:sqlite3/sqlite3.dart';

const _page = '''
<html><body><article>
<p>正文第一段，长度足够被识别为文章主体内容，包含逗号，也包含别的标点符号。</p>
<details open>
<summary>点我展开更多内容</summary>
<p>折叠里面的第一段内容，长度足够，包含逗号和一些详细说明文字。</p>
<p>折叠里面的第二段内容，长度足够，包含逗号和一些详细说明文字，还有 <a href="/more">链接</a>。</p>
</details>
<p>正文最后一段，长度足够，包含逗号和一些详细说明文字，用来保证提取正常。</p>
</article></body></html>''';

void main() {
  group('details/summary 可折叠结构', () {
    test('提取时不把 details 拆平，summary 与正文都保留', () {
      final a = extractReadable(_page, url: 'https://example.com/p');
      final d = a.blocks.where((b) => b.kind == BlockKind.details).toList();
      expect(d, hasLength(1));
      final b = d.first;
      expect(b.html, contains('<details'));
      expect(b.html, contains('<summary>点我展开更多内容</summary>'));
      expect(b.html, contains('open'));
      expect(b.html, contains('折叠里面的第一段'));
      expect(b.text, contains('[[D0]] 点我展开更多内容'));
      expect(b.translatable, isTrue);
    });

    test('details 嵌在 div 里（目录那种）也不会被包进 <p> 压平', () {
      const html = '''
<html><body><article>
<div class="post">
<p>正文第一段，长度足够被识别为文章主体内容，包含逗号，也包含别的标点符号。</p>
<div class="toc"><details><summary>Table of Contents</summary>
<div><ul><li><a href="#a">First Section</a></li><li><a href="#b">Second Section</a></li></ul></div>
</details></div>
<p>正文最后一段，长度足够，包含逗号和一些详细说明文字，用来保证提取正常。</p>
</div>
</article></body></html>''';
      final a = extractReadable(html, url: 'https://example.com/p');
      final d = a.blocks.where((b) => b.kind == BlockKind.details).toList();
      expect(d, hasLength(1));
      expect(d.first.html, startsWith('<details'));
      expect(a.blocks.any((b) => b.kind == BlockKind.paragraph && b.html.contains('<details')),
          isFalse, reason: '不能把 details 塞进 <p>');
    });

    test('译文按标记写回，标签层级和链接保持', () {
      final a = extractReadable(_page, url: 'https://example.com/p');
      final b = a.blocks.firstWhere((x) => x.kind == BlockKind.details);
      final translated = b.text
          .replaceAll('点我展开更多内容', '点击展开')
          .replaceAll('折叠里面的第一段内容，长度足够，包含逗号和一些详细说明文字。', '第一段译文')
          .replaceAll('折叠里面的第二段内容，长度足够，包含逗号和一些详细说明文字，还有', '第二段译文，还有')
          .replaceAll('链接', '链接');
      final html = restoreDetailsHtml(b.html, translated);
      expect(html, contains('<details'));
      expect(html, contains('<summary>点击展开</summary>'));
      expect(html, contains('第一段译文'));
      expect(html, contains('第二段译文'));
      expect(html, contains('<a href="https://example.com/more">'));
    });
  });

  test('旧缓存里被塞进 <p> 的 details 会自动升级，旧译文缓存作废重翻', () async {
    final db = Db.forTesting(sqlite3.openInMemory());
    final fid = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(fid, [
      ParsedItem(guid: 'a', title: 'Old Cache', contentHtml: '<p>${'body text. ' * 30}</p>'),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final id = db.articles().first.id;
    db.saveBlocks(id, const [
      Block(
        kind: BlockKind.paragraph,
        html: '<p><details> <summary>Table of Contents</summary><div><ul><li>First Section</li></ul></div></details></p>',
        text: 'Table of Contents First Section',
      ),
    ], ContentSource.web);
    db.setContentSource(id, ContentSource.web);
    db.saveTranslation(id, 0, 'zh-CN', 'h', '目录 第一节', source: ContentSource.web);

    final c = ReaderController(
      db: db,
      service: TranslationService(engine: _EchoEngine()),
      article: db.article(id)!,
      targetLang: 'zh-CN',
      initialMode: ReaderMode.original,
      fetchPolicy: FetchPolicy.never,
    );
    await c.load();

    expect(c.blocks, hasLength(1));
    final b = c.blocks.first;
    expect(b.kind, BlockKind.details);
    expect(b.html, contains('<details'));
    expect(b.text, contains('[[D0]]'));
    expect(c.translations[0], isNull, reason: '旧译文没有 details 标记，要作废重翻');

    await c.translate();
    final tr = c.translations[0]!;
    expect(tr, contains('[[D0]]'));
    final html = restoreDetailsHtml(b.html, tr);
    expect(html, contains('<details'));
    expect(html, contains('<summary>'));
    db.close();
  });

  testWidgets('只显示译文时 details 仍可折叠/展开', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.setSetting('autoTranslate', '0');
    final fid = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(fid, [
      ParsedItem(
        guid: 'a',
        title: 'Details Article',
        url: 'https://x.com/a',
        contentHtml: '<p>${'body text. ' * 30}</p>',
      ),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final id = db.articles().first.id;
    db.saveBlocks(id, const [
      Block(
        kind: BlockKind.details,
        html: '<details><summary>点我展开</summary><p>折叠内容原文文字</p></details>',
        text: '[[D0]] 点我展开 [[D1]] 折叠内容原文文字',
      ),
    ], ContentSource.web);
    db.setContentSource(id, ContentSource.web);
    db.setViewMode(id, 'translated');
    db.saveTranslation(
      id,
      0,
      'zh-CN',
      'h',
      '[[D0]] 点击展开 [[D1]] 折叠内容译文',
      source: ContentSource.web,
    );

    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    addTearDown(db.close);

    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: const MaterialApp(
        home: Scaffold(body: ReaderView(articleId: 1, showHeader: false, onBack: _noop)),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 默认折叠：summary 在，正文不在
    expect(find.textContaining('点击展开', findRichText: true), findsOneWidget);
    expect(find.textContaining('折叠内容译文', findRichText: true), findsNothing);

    await tester.tap(find.textContaining('点击展开', findRichText: true).first);
    await tester.pumpAndSettle();
    expect(find.textContaining('折叠内容译文', findRichText: true), findsOneWidget);
  });
}

class _EchoEngine implements TranslationEngine {
  @override
  String get id => 'echo';
  @override
  String get name => 'echo';
  @override
  Future<String> translate(String text, {required String target, String? source}) async => text;
}

void _noop() {}
