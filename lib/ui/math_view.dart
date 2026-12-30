import 'package:material_ui/material_ui.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_widget_from_html/flutter_widget_from_html.dart';
import 'package:html/dom.dart' as dom;

import '../data/math_markup.dart';

const _monoFallback = ['Menlo', 'Consolas', 'Courier New', 'monospace'];

TextStyle _mathStyle(TextStyle style) => style.copyWith(
      color: style.color ?? const Color(0xFF000000),
      fontSize: style.fontSize ?? 17,
    );

/// 裸的公式 Widget（行内 / 行间由 [display] 决定）。
Widget buildMathWidget(
  String tex, {
  required bool display,
  required TextStyle style,
  Key? key,
}) {
  final effective = _mathStyle(style);
  return Math.tex(
    tex,
    key: key,
    mathStyle: display ? MathStyle.display : MathStyle.text,
    textStyle: effective,
    onErrorFallback: (err) => Text(
      tex,
      style: effective.copyWith(
        fontFamily: effective.fontFamily ?? 'monospace',
        fontFamilyFallback: effective.fontFamilyFallback ?? _monoFallback,
        fontSize: (effective.fontSize ?? 17) * 0.92,
      ),
    ),
  );
}

/// 行间公式：居中，太宽时横向滚动，手机窄屏不会溢出。
class DisplayMath extends StatelessWidget {
  const DisplayMath({super.key, required this.tex, required this.style});

  final String tex;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final math = buildMathWidget(tex, display: true, style: style);
    // 不用 LayoutBuilder：IntrinsicHeight / 表格单元格这类需要 intrinsic 尺寸的
    // 父节点里，LayoutBuilder 会直接抛「不支持 intrinsic dimensions」。
    // 横向滚动包一层 Center：放得下就居中，放不下就能横滑。
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Center(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: math,
        ),
      ),
    );
  }
}

/// 给 flutter_widget_from_html 的 customWidgetBuilder 用：
/// 行内公式包成 InlineCustomWidget，行间公式返回块级 Widget。
Widget? buildHtmlMathWidget(dom.Element el, {required TextStyle style}) {
  if (!isMathElement(el)) return null;
  final tex = mathTexOf(el)?.trim();
  if (tex == null || tex.isEmpty) return null;

  if (mathIsDisplay(el)) {
    return DisplayMath(tex: tex, style: style);
  }
  return InlineCustomWidget(
    alignment: PlaceholderAlignment.middle,
    // 行内公式比所在单元格/栏宽还宽时缩一点，别把 RenderLine 撑出 overflow
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: buildMathWidget(tex, display: false, style: style),
    ),
  );
}

/// 把纯文本（比如译文）里的 `$...$` / `$$...$$` 公式也渲染出来。
///
/// 没有公式时保持普通 [Text]，这样列表/测试里的 find.text 行为不变。
Widget buildMathText(
  String text, {
  required TextStyle style,
  TextAlign? textAlign,
}) {
  final segments = splitMathText(text);
  if (!segments.any((s) => s.tex != null)) {
    return Text(text, style: style, textAlign: textAlign);
  }

  final hasDisplay = segments.any((s) => s.tex != null && s.display);
  if (!hasDisplay) {
    return Text.rich(
      TextSpan(children: _inlineSpans(segments, style)),
      style: style,
      textAlign: textAlign,
    );
  }

  final children = <Widget>[];
  var current = <InlineSpan>[];

  void flush() {
    if (current.isEmpty) return;
    children.add(Text.rich(
      TextSpan(children: current),
      style: style,
      textAlign: textAlign,
    ));
    current = <InlineSpan>[];
  }

  for (final seg in segments) {
    if (seg.tex != null && seg.display) {
      flush();
      children.add(DisplayMath(tex: seg.tex!, style: style));
    } else if (seg.text != null) {
      current.add(TextSpan(text: seg.text));
    } else if (seg.tex != null) {
      current.add(WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: buildMathWidget(seg.tex!, display: false, style: style),
      ));
    }
  }
  flush();

  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: children,
  );
}

List<InlineSpan> _inlineSpans(List<MathSegment> segments, TextStyle style) {
  final spans = <InlineSpan>[];
  for (final seg in segments) {
    if (seg.text != null) {
      spans.add(TextSpan(text: seg.text));
    } else if (seg.tex != null) {
      spans.add(WidgetSpan(
        alignment: PlaceholderAlignment.middle,
        child: buildMathWidget(seg.tex!, display: false, style: style),
      ));
    }
  }
  return spans;
}
