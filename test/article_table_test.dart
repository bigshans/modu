import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/ui/article_table.dart';

/// 正文表格：以前直接把表格丢给 HtmlWidget，列宽按「不折行」算，
/// 表比屏幕宽、右边被裁掉、字号还跟正文一样大。现在自己排版。
void main() {
  Widget wrap(Widget child, {double width = 360}) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(width: width, child: child),
          ),
        ),
      );

  const style = TextStyle(fontSize: 17.5, height: 1.85);

  /// 单元格和兜底的 HtmlWidget 都直接画 RichText，不走 Text
  Finder rich(String s) => find.text(s, findRichText: true);

  testWidgets('表格按行渲染，表头、单元格都在，且不撑破屏幕', (tester) async {
    const html = '<table>'
        '<caption>季度对比</caption>'
        '<thead><tr><th>季度</th><th align="right">营收</th></tr></thead>'
        '<tbody><tr><td>Q1</td><td align="right">12.4</td></tr>'
        '<tr><td>Q2</td><td align="right">15.1</td></tr></tbody></table>';

    await tester.pumpWidget(wrap(const ArticleTable(html: html, bodyStyle: style)));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('季度对比'), findsOneWidget);
    for (final text in ['季度', '营收', 'Q1', '12.4', 'Q2', '15.1']) {
      expect(rich(text), findsOneWidget, reason: '缺少 $text');
    }

    // 列少的时候铺满栏宽，不需要横向滚动
    expect(find.byType(SingleChildScrollView), findsNothing);
    final tableWidth = tester.getSize(find.byType(ArticleTable)).width;
    expect(tableWidth, lessThanOrEqualTo(360));
  });

  testWidgets('列多到挤不下时给横向滚动，而不是把右边裁掉', (tester) async {
    const html = '<table><tr><th>#</th><th>A</th><th>B</th><th>C</th><th>D</th><th>E</th></tr>'
        '<tr><td>1</td><td>alpha</td><td>b</td><td>c</td><td>d</td><td>e</td></tr></table>';

    await tester.pumpWidget(wrap(const ArticleTable(html: html, bodyStyle: style)));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(Scrollbar), findsOneWidget);
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    // 每一列都还在树里，只是要滑过去看
    for (final text in ['#', 'A', 'B', 'C', 'D', 'E', 'alpha']) {
      expect(rich(text), findsOneWidget);
    }
  });

  testWidgets('colspan 会让单元格占两列的宽度', (tester) async {
    const html = '<table>'
        '<tr><th colspan="2">合计</th><th>同比</th></tr>'
        '<tr><td>Q1</td><td>12.4</td><td>+8%</td></tr></table>';

    await tester.pumpWidget(wrap(const ArticleTable(html: html, bodyStyle: style)));
    await tester.pumpAndSettle();

    final flexes = tester
        .widgetList<Expanded>(find.byType(Expanded))
        .map((e) => e.flex)
        .toList();
    // 第一行：合计占两列，同比占一列
    expect(flexes.take(2).toList(), [2, 1]);
  });

  testWidgets('解析不出表格结构时退回 HtmlWidget，内容不丢', (tester) async {
    const html = '<p>这不是表格</p>';
    await tester.pumpWidget(wrap(const ArticleTable(html: html, bodyStyle: style)));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(rich('这不是表格'), findsOneWidget);
  });
}
