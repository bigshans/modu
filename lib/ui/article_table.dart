import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_widget_from_html/flutter_widget_from_html.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import '../theme.dart';
import 'math_view.dart';
import 'motion.dart';

/// 正文里的一张表格。
///
/// 交给 HtmlWidget 渲染时，表格在阅读页这种窄栏里基本没法看：列宽是按「永不折行」
/// 算出来的，整张表比屏幕宽，右边直接被裁掉，字号还跟正文一样大。
/// 所以这里自己解析、自己排版：
/// - 单元格内的文字照常折行，字号收到 14.5；
/// - 相邻单元格画细网格线，表头加底色加粗；
/// - 列多到挤不下时才横向滚动，列少的时候铺满栏宽。
class ArticleTable extends StatefulWidget {
  const ArticleTable({
    super.key,
    required this.html,
    required this.bodyStyle,
    this.onTapUrl,
    this.imageBuilder,
  });

  final String html;

  /// 正文的字体设置（字号会在这里面再收小一点，并保持字体一致）
  final TextStyle bodyStyle;

  final ValueChanged<String>? onTapUrl;
  final Widget Function(String src)? imageBuilder;

  @override
  State<ArticleTable> createState() => _ArticleTableState();
}

class _ArticleTableState extends State<ArticleTable> {
  /// 每列的最小宽度：低于这个宽度中文就没法读了，宁可横向滚
  static const _minColumnWidth = 84.0;

  /// hairline 网格线：比正文边框再细一点，表格不抢内容
  static const _hairline = 0.5;

  final _scroll = ScrollController();

  /// 解析结果缓存：只有 html 变了才重新解析，hover 等状态变化不重复解析
  _Table? _parsed;

  /// 当前鼠标悬停的行（桌面端横向对齐阅读用）。用 ValueNotifier 只重建
  /// 行的背景动画，不重建整张表（更不重建每格的 HtmlWidget）。
  final _hover = ValueNotifier<int?>(null);

  @override
  void initState() {
    super.initState();
    _parsed = _parse(widget.html);
  }

  @override
  void didUpdateWidget(covariant ArticleTable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.html != widget.html) {
      _parsed = _parse(widget.html);
      _hover.value = null;
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    _hover.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppColors.of(context);
    final table = _parsed;
    if (table == null) {
      // 表格结构稀奇古怪（嵌套表、只写了 CSS display:table 的 div 之类）时
      // 不硬撑，退回 HtmlWidget，至少不会丢内容
      final fallbackStyle = widget.bodyStyle.copyWith(fontSize: 14.5, height: 1.55);
      return _Appear(
        child: HtmlWidget(
          widget.html,
          textStyle: fallbackStyle,
          customStylesBuilder: (el) => switch (el.localName) {
            'table' => {'margin': '0', 'border-collapse': 'collapse'},
            'th' || 'td' => {
              'padding': '7px 10px',
              'border': '0.5px solid ${_hex(p.border)}',
            },
            _ => null,
          },
          customWidgetBuilder: (el) {
            final math = buildHtmlMathWidget(el, style: fallbackStyle);
            if (math != null) return math;
            if (el.localName != 'img') return null;
            final src = el.attributes['src'];
            if (src == null || src.isEmpty || widget.imageBuilder == null) return null;
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: widget.imageBuilder!(src),
            );
          },
          onTapUrl: (url) {
            widget.onTapUrl?.call(url);
            return true;
          },
        ),
      );
    }

    final columns = math.max(1, table.columns);
    final fontSize = 14.5;
    final hasSpan = table.rows.any((r) => r.cells.any((c) => c.span != 1));
    // 公式渲染树里带 LayoutBuilder，不能放进需要 intrinsic 尺寸的父节点
    //（IntrinsicHeight 会直接抛「LayoutBuilder does not support intrinsic dimensions」）。
    final hasMath = widget.html.contains('modu-math') || widget.html.contains('data-tex');

    return _Appear(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final tableWidth = math.max(width, columns * _minColumnWidth);
          final Widget rows;
          if (hasSpan) {
            final column = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var r = 0; r < table.rows.length; r++)
                  Builder(builder: (_) {
                    final row = Row(
                      crossAxisAlignment: hasMath
                          ? CrossAxisAlignment.start
                          : CrossAxisAlignment.stretch,
                      children: [
                        for (final cell in table.rows[r].cells)
                          Expanded(
                            flex: cell.span,
                            child: _cell(p, cell, fontSize, r == 0, r),
                          ),
                      ],
                    );
                    return hasMath ? row : IntrinsicHeight(child: row);
                  }),
              ],
            );
            rows = column;
          } else {
            // 普通表格直接用 Table：等高由行布局保证，不需要 intrinsic，公式也能放。
            rows = Table(
              defaultColumnWidth: const FlexColumnWidth(),
              defaultVerticalAlignment: TableCellVerticalAlignment.fill,
              children: [
                for (var r = 0; r < table.rows.length; r++)
                  TableRow(
                    children: [
                      for (var c = 0; c < columns; c++)
                        if (c < table.rows[r].cells.length)
                          _cell(p, table.rows[r].cells[c], fontSize, r == 0, r)
                        else
                          const SizedBox.shrink(),
                    ],
                  ),
              ],
            );
          }
          final body = SizedBox(
            width: tableWidth,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (table.caption.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      table.caption,
                      style: widget.bodyStyle.copyWith(fontSize: 13, color: p.muted),
                    ),
                  ),
                rows,
              ],
            ),
          );

          final scrollable = tableWidth > width;
          final content = DecoratedBox(
            decoration: BoxDecoration(
              // 只画上、左两条：右边和下边由每个单元格自己的边框收口，
              // 否则最后一列/最后一行会叠成双线
              border: Border(
                top: BorderSide(color: p.border, width: _hairline),
                left: BorderSide(color: p.border, width: _hairline),
              ),
            ),
            child: body,
          );

          if (!scrollable) return content;
          // 列太多只能横向滚。桌面端滚轮默认是竖向的，不给根滚动条就等于「看不见」。
          return Scrollbar(
            controller: _scroll,
            thumbVisibility: true,
            child: SingleChildScrollView(
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              child: content,
            ),
          );
        },
      ),
    );
  }

  Widget _cell(
    AppPalette p,
    _Cell cell,
    double fontSize,
    bool firstRow,
    int row,
  ) {
    final header = cell.header || firstRow;
    final hovers = row > 0;
    final style = widget.bodyStyle.copyWith(
      fontSize: fontSize,
      height: 1.5,
      fontWeight: header ? FontWeight.w600 : FontWeight.w400,
      color: p.text,
    );

    // fwfh 的 text-align 认 CSS 不认参数，包一层 div 把对齐传下去
    final inner = cell.align == null
        ? cell.html
        : '<div style="text-align: ${_cssAlign(cell.align!)}">${cell.html}</div>';

    final content = HtmlWidget(
      inner,
      textStyle: style,
      customStylesBuilder: (el) => switch (el.localName) {
        'p' || 'div' || 'span' || 'section' => {'margin': '0', 'padding': '0'},
        'a' => {'color': _hex(p.link), 'text-decoration': 'none'},
        'code' => {
          'background-color': _hex(p.surfaceAlt),
          'padding': '0.1em 0.28em',
          'font-size': '0.92em',
        },
        'pre' => {'margin': '0', 'padding': '0', 'font-size': '0.92em'},
        'ul' => {'margin': '0', 'padding-left': '1.1em'},
        'ol' => {'margin': '0', 'padding-left': '1.3em'},
        'li' => {'margin': '0 0 0.15em 0'},
        'img' => {'max-width': '100%'},
        _ => null,
      },
      customWidgetBuilder: (el) {
        final math = buildHtmlMathWidget(el, style: style);
        if (math != null) return math;
        if (el.localName != 'img') return null;
        final src = el.attributes['src'];
        if (src == null || src.isEmpty || widget.imageBuilder == null) return null;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: widget.imageBuilder!(src),
        );
      },
      onTapUrl: (url) {
        widget.onTapUrl?.call(url);
        return true;
      },
    );

    return MouseRegion(
      // 表体行（包括行内的 th 单元格）都参与整行高亮，鼠标滑过 th 不断行
      onEnter: hovers
          ? (_) {
              if (_hover.value != row) _hover.value = row;
            }
          : null,
      onExit: hovers
          ? (_) {
              if (_hover.value == row) _hover.value = null;
            }
          : null,
      child: ValueListenableBuilder<int?>(
        valueListenable: _hover,
        child: content,
        builder: (context, hoverRow, child) {
          final hovered = hovers && !header && hoverRow == row;
          return AnimatedContainer(
            duration: Motion.hover,
            curve: Motion.colorEase,
            decoration: BoxDecoration(
              color: header
                  ? p.surfaceAlt.withValues(alpha: 0.55)
                  : hovered
                  ? p.surfaceAlt.withValues(alpha: 0.4)
                  : null,
              border: Border(
                right: BorderSide(color: p.border, width: _hairline),
                bottom: BorderSide(color: p.border, width: _hairline),
              ),
            ),
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            child: child,
          );
        },
      ),
    );
  }

  static String _hex(Color c) =>
      '#${c.toARGB32().toRadixString(16).padLeft(8, '0').substring(2)}';

  static String _cssAlign(TextAlign align) => switch (align) {
    TextAlign.center => 'center',
    TextAlign.right || TextAlign.end => 'right',
    TextAlign.justify => 'justify',
    _ => 'left',
  };

  /// 解析出「行 → 单元格」。解析不出结构就返回 null，让调用方退回去。
  static _Table? _parse(String html) {
    final dom.Element? el;
    try {
      el = html_parser.parseFragment(html).querySelector('table');
    } catch (_) {
      return null;
    }
    if (el == null) return null;

    // 只认这一层 table 的行，嵌套表格的行留给单元格自己渲染
    final groups = <dom.Element>[
      el,
      ...el.children.where(
        (e) => const {'thead', 'tbody', 'tfoot'}.contains(e.localName),
      ),
    ];

    final rows = <_Row>[];
    for (final group in groups) {
      for (final tr in group.children.where((e) => e.localName == 'tr')) {
        final cells = <_Cell>[];
        for (final td in tr.children) {
          final tag = td.localName;
          if (tag != 'td' && tag != 'th') continue;
          cells.add(_Cell(
            html: td.innerHtml,
            header: tag == 'th',
            span: _intAttr(td, 'colspan'),
            align: _alignOf(td),
          ));
        }
        if (cells.isNotEmpty) rows.add(_Row(cells));
      }
    }
    if (rows.isEmpty) return null;

    var caption = '';
    for (final child in el.children) {
      if (child.localName == 'caption') {
        caption = child.text.trim();
        break;
      }
    }

    return _Table(
      rows: rows,
      columns: rows.map((r) => r.cells.fold(0, (s, c) => s + c.span)).reduce(math.max),
      caption: caption,
    );
  }

  static int _intAttr(dom.Element el, String name) {
    final v = int.tryParse(el.attributes[name] ?? '');
    return (v == null || v < 1) ? 1 : v;
  }

  /// 对齐只认 align 属性和行内 text-align，别的花活不管
  static TextAlign? _alignOf(dom.Element el) {
    final inline = RegExp(r'text-align\s*:\s*([a-z-]+)', caseSensitive: false)
            .firstMatch(el.attributes['style'] ?? '')
            ?.group(1) ??
        '';
    final raw = '${el.attributes['align'] ?? ''} $inline';
    if (raw.contains('center')) return TextAlign.center;
    if (raw.contains('right')) return TextAlign.right;
    if (raw.contains('justify')) return TextAlign.justify;
    return null;
  }
}

class _Table {
  _Table({required this.rows, required this.columns, required this.caption});

  final List<_Row> rows;
  final int columns;
  final String caption;
}

class _Row {
  _Row(this.cells);
  final List<_Cell> cells;
}

class _Cell {
  _Cell({
    required this.html,
    required this.header,
    required this.span,
    required this.align,
  });

  final String html;
  final bool header;
  final int span;
  final TextAlign? align;
}

/// 表格出现时轻淡入（只做一次，不随重建重播）。
class _Appear extends StatelessWidget {
  const _Appear({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Motion.normal,
      curve: Motion.ease,
      builder: (context, v, child) => Opacity(opacity: v, child: child),
      child: child,
    );
  }
}
