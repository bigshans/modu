import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/db.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/models.dart';
import 'package:modu/state/providers.dart';
import 'package:modu/theme.dart';
import 'package:modu/ui/reader_view.dart';
import 'package:modu/ui/settings_page.dart';
import 'package:modu/ui/webview_js.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  testWidgets('正文字号与正文字体改动会立刻反映到正文', (tester) async {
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
        html: '<p>hello world</p>',
        text: 'hello world',
      ),
    ];
    db.saveBlocks(id, blocks, ContentSource.feed);
    db.setContentSource(id, ContentSource.feed);

    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: MaterialApp(
        home: Scaffold(body: ReaderView(articleId: id, onBack: () {})),
      ),
    ));
    await tester.pumpAndSettle();

    TextStyle? bodyStyle() {
      for (final e in find.byType(RichText).evaluate()) {
        final w = e.widget as RichText;
        if (w.text.toPlainText().contains('hello world')) {
          return (w.text as TextSpan).style;
        }
      }
      return null;
    }

    final before = bodyStyle()!;
    expect(before.fontSize, closeTo(17.5, 0.001));

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ReaderView)),
    );
    container.read(readerFontScaleProvider.notifier).set(1.5);
    await tester.pumpAndSettle();
    expect(bodyStyle()!.fontSize, closeTo(26.25, 0.001));

    container.read(readerFontProvider.notifier).set(ReaderFont.sans);
    await tester.pumpAndSettle();
    expect(bodyStyle()!.fontFamily, 'Noto Sans CJK SC');

    // 持久化：下次启动仍然读得到
    expect(db.setting('readerFontScale'), '1.50');
    db.close();
  });

  testWidgets('设置页的正文预览跟随字体与字号实时变化', (tester) async {
    tester.view.physicalSize = const Size(1000, 6000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final db = Db.forTesting(sqlite3.openInMemory());
    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db)],
      child: const MaterialApp(home: SettingsPage()),
    ));
    await tester.pumpAndSettle();

    Text previewText() => tester.widget<Text>(
      find.textContaining('读书是为了遇见更好的自己'),
    );
    expect(previewText().style!.fontSize, closeTo(17.5, 0.001));

    final container = ProviderScope.containerOf(
      tester.element(find.byType(SettingsPage)),
    );
    container.read(readerFontScaleProvider.notifier).set(1.4);
    await tester.pumpAndSettle();
    expect(previewText().style!.fontSize, closeTo(24.5, 0.001));

    container.read(readerFontProvider.notifier).set(ReaderFont.sans);
    await tester.pumpAndSettle();
    expect(previewText().style!.fontFamily, 'Noto Sans CJK SC');

    // 可以直接手填百分比，回车提交后预览与存储同步更新
    final field = find.byKey(const ValueKey('reader-font-size-field'));
    expect(tester.widget<TextField>(field).controller!.text, '140');
    await tester.enterText(field, '130');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(previewText().style!.fontSize, closeTo(22.75, 0.001));
    expect(db.setting('readerFontScale'), '1.30');

    // 超范围自动夹到 150%，非法输入恢复原值
    await tester.enterText(field, '999');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(previewText().style!.fontSize, closeTo(26.25, 0.001));
    expect(db.setting('readerFontScale'), '1.50');
    expect(tester.widget<TextField>(field).controller!.text, '150');

    // 界面缩放也是步进器，可点 ± 也可手填
    final scaleField = find.byKey(const ValueKey('ui-scale-field'));
    expect(tester.widget<TextField>(scaleField).controller!.text, '100');
    await tester.tap(find.byTooltip('放大界面'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(scaleField).controller!.text, '110');
    expect(db.setting('uiScale'), '1.10');
    await tester.tap(find.byTooltip('缩小界面'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(scaleField).controller!.text, '100');
    await tester.enterText(scaleField, '85');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(db.setting('uiScale'), '0.85');
    expect(tester.widget<TextField>(scaleField).controller!.text, '85');
    db.close();
  });

  test('内嵌阅读样式脚本带上字号与字体', () {
    final js = buildReaderOnJs(
      '<p>正文</p>',
      fontSize: 27,
      fontFamily: '"Noto Serif CJK SC",Georgia',
    );
    expect(js.contains('root.style.fontSize = "27.0px"'), isTrue);
    expect(js.contains('root.style.fontFamily ='), isTrue);
    expect(js.contains('Noto Serif CJK SC'), isTrue);
    final styleJs = buildReaderStyleJs(
      fontSize: 18,
      fontFamily: '"Noto Serif CJK SC"',
    );
    expect(styleJs.contains('root.style.fontSize = "18.0px"'), isTrue);
    expect(styleJs.contains('root.style.fontFamily'), isTrue);
  });
}
