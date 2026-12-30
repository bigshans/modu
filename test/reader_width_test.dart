import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/models.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/ui/reader_view.dart';
import 'package:modu/ui/settings_page.dart';
import 'package:modu/ui/webview_js.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  testWidgets('正文宽度支持固定值、自适应，并实时作用于阅读页', (tester) async {
    final db = Db.forTesting(sqlite3.openInMemory());
    db.setSetting('autoTranslate', '0');
    db.setSetting('autoReadOnView', '0');
    final fid = db.addFeed(url: 'https://x.com/f', title: 'X');
    db.insertArticles(fid, [
      ParsedItem(
        guid: 'a',
        title: 'An Article',
        url: 'https://x.com/a',
        contentHtml: '<p>hi</p>',
      ),
    ], now: () => DateTime.now().millisecondsSinceEpoch);
    final id = db.articles().first.id;
    const blocks = [
      Block(
        kind: BlockKind.paragraph,
        html: '<p>hello width</p>',
        text: 'hello width',
      ),
    ];
    db.saveBlocks(id, blocks, ContentSource.feed);
    db.setContentSource(id, ContentSource.feed);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [dbProvider.overrideWithValue(db)],
        child: MaterialApp(
          home: Scaffold(
            body: ReaderView(articleId: id, onBack: () {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    BoxConstraints? contentBox() {
      final f = find.byKey(const ValueKey('reader-content-width-box'));
      if (f.evaluate().isEmpty) return null;
      return tester.widget<ConstrainedBox>(f).constraints;
    }

    expect(contentBox()!.maxWidth, 680);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ReaderView)),
    );
    container.read(readerWidthProvider.notifier).set(960);
    await tester.pumpAndSettle();
    expect(contentBox()!.maxWidth, 960);
    expect(db.setting('readerWidth'), '960');
    expect(db.setting('readerWidthAuto'), '0');

    container.read(readerWidthProvider.notifier).setAuto(true);
    await tester.pumpAndSettle();
    expect(contentBox()!.maxWidth, double.infinity);
    expect(db.setting('readerWidthAuto'), '1');
    expect(
      container.read(readerWidthProvider).width,
      960,
      reason: '切回自适应后仍记住上次的手动宽度',
    );

    // 手填超过范围夹到上限，并自动退出自适应
    container.read(readerWidthProvider.notifier).set(9999);
    expect(container.read(readerWidthProvider).width, 1400);
    expect(container.read(readerWidthProvider).auto, isFalse);
    db.close();
  });

  testWidgets('设置页可切换自适应与手填正文宽度', (tester) async {
    tester.view.physicalSize = const Size(1000, 6000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = Db.forTesting(sqlite3.openInMemory());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [dbProvider.overrideWithValue(db)],
        child: const MaterialApp(home: SettingsPage()),
      ),
    );
    await tester.pumpAndSettle();

    // 设置页只显示当前值，点开后弹窗里调节
    expect(find.text('680 px'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('reader-width-entry')));
    await tester.pumpAndSettle();

    final field = find.byKey(const ValueKey('reader-width-field'));
    expect(tester.widget<TextField>(field).controller!.text, '680');

    await tester.tap(find.byTooltip('增大正文宽度'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, '720');
    expect(db.setting('readerWidth'), '720');

    await tester.enterText(field, '900');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(db.setting('readerWidth'), '900');
    expect(db.setting('readerWidthAuto'), '0');

    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(Switch),
      ),
    );
    await tester.pumpAndSettle();
    expect(db.setting('readerWidthAuto'), '1');

    // 自适应下固定宽度控件禁用；关掉后回到上次的固定宽度
    expect(find.byTooltip('减小正文宽度'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(Switch),
      ),
    );
    await tester.pumpAndSettle();
    expect(db.setting('readerWidthAuto'), '0');
    await tester.tap(find.byTooltip('减小正文宽度'));
    await tester.pumpAndSettle();
    expect(db.setting('readerWidth'), '860');

    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.text('860 px'), findsOneWidget);
    db.close();
  });

  test('内嵌阅读支持固定宽度与自适应', () {
    final fixed = buildReaderOnJs(
      '<div class="modu-reader-inner"><p>正文</p></div>',
      width: 900,
    );
    expect(fixed.contains('inner.style.maxWidth = "900px"'), isTrue);

    final auto = buildReaderOnJs(
      '<div class="modu-reader-inner"><p>正文</p></div>',
      widthAuto: true,
    );
    expect(auto.contains('inner.style.maxWidth = "none"'), isTrue);

    final styleFixed = buildReaderStyleJs(fontSize: 18, width: 840);
    expect(styleFixed.contains('inner.style.maxWidth = "840px"'), isTrue);
    final styleAuto = buildReaderStyleJs(fontSize: 18, widthAuto: true);
    expect(styleAuto.contains('inner.style.maxWidth = "none"'), isTrue);
  });
}
