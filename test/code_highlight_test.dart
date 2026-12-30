import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/code_highlight.dart';

List<CodeToken> _tokensOf(String code, String? lang, CodeTokenKind kind) =>
    highlightCode(code, lang).where((t) => t.kind == kind).toList();

String _concat(List<CodeToken> tokens) => tokens.map((t) => t.text).join();

void main() {
  test('从代码块 HTML 里识别语言', () {
    expect(
      codeLanguageOf('<pre><code class="language-dart">void main() {}</code></pre>'),
      'dart',
    );
    expect(
      codeLanguageOf('<pre class="lang-py"><code>x = 1</code></pre>'),
      'python',
    );
    expect(
      codeLanguageOf('<pre><code data-lang="rust">fn main() {}</code></pre>'),
      'rust',
    );
    expect(
      codeLanguageOf('<pre><code class="hljs language-ts">let x = 1</code></pre>'),
      'typescript',
    );
    expect(codeLanguageOf('<pre><code class="hljs">plain</code></pre>'), isNull);
    expect(codeLanguageOf('<pre>no attrs</pre>'), isNull);
  });

  test('不管什么语言，token 拼回去等于原文', () {
    const samples = <String, String>{
      'dart': '''
import 'dart:async';

/// 文档注释
Future<void> main() async {
  final name = "世界";
  final n = 0xFF + 3.14e2;
  print('\$name: \$n');
}
''',
      'python': '''
# 注释
def hello(name):
    """三引号 docstring"""
    return f"hi {name}"
''',
      'rust': '''
fn longest<'a>(a: &'a str, b: &'a str) -> &'a str {
    // 生命周期不是字符串
    if a.len() > b.len() { a } else { b }
}
''',
      'javascript': '''
const s = `多行
模板串 \${x}`;
/* 块注释 */
function f(a) { return a ?? 42; }
''',
      'html': '''<!DOCTYPE html>
<!-- 注释 -->
<div class="box" data-x='1'>文本 &amp; 内容</div>
''',
      'css': '''/* 注释 */
.btn { color: #ff8800; margin: 12px; }
''',
      'shell': '''#!/bin/bash
# 注释
export PATH="\$PATH:/opt/bin"
echo "hi" | grep -q hi && true
''',
      'sql': '''select count(*) from users where id = 1 -- 注释
''',
      'go': '''package main
func main() { s := `原始
字符串`; _ = s }
''',
      'unknown-lang': '''if (a < b) { x = "s"; } else { y = 1; }''',
    };
    for (final e in samples.entries) {
      final tokens = highlightCode(e.value, e.key);
      expect(_concat(tokens), e.value, reason: '语言 ${e.key} 丢了字符');
    }
    // 没传语言也要能走通用扫描
    expect(_concat(highlightCode(samples['dart']!, null)), samples['dart']);
  });

  test('Dart：关键字 / 类型 / 函数 / 字符串 / 注释 / 数字', () {
    const code = '''
final n = 1;
final s = "hi";
// 说明
Widget build(BuildContext ctx) {
  print(count);
}
''';
    final tokens = highlightCode(code, 'dart');
    final keywords = _tokensOf(code, 'dart', CodeTokenKind.keyword).map((t) => t.text);
    final types = _tokensOf(code, 'dart', CodeTokenKind.type).map((t) => t.text);
    final functions = _tokensOf(code, 'dart', CodeTokenKind.function).map((t) => t.text);
    final strings = _tokensOf(code, 'dart', CodeTokenKind.string).map((t) => t.text);
    final comments = _tokensOf(code, 'dart', CodeTokenKind.comment).map((t) => t.text);
    final numbers = _tokensOf(code, 'dart', CodeTokenKind.number).map((t) => t.text);
    final plain = _tokensOf(code, 'dart', CodeTokenKind.plain).map((t) => t.text).join();
    expect(keywords, contains('final'));
    expect(types, containsAll(['Widget', 'BuildContext']));
    expect(functions, containsAll(['build', 'print']));
    expect(strings, ['"hi"']);
    expect(comments, ['// 说明']);
    expect(numbers, ['1']);
    expect(plain.contains('count'), isTrue); // 普通变量不上色
    expect(tokens, isNotEmpty);
  });

  test('Python：三引号、# 注释、self 关键字', () {
    const code = '''
# 注释
class A:
    """doc"""
    def f(self):
        return 42
''';
    final comments = _tokensOf(code, 'python', CodeTokenKind.comment).map((t) => t.text);
    final strings = _tokensOf(code, 'python', CodeTokenKind.string).map((t) => t.text);
    final keywords = _tokensOf(code, 'python', CodeTokenKind.keyword).map((t) => t.text);
    expect(comments, contains('# 注释'));
    expect(strings, contains('"""doc"""'));
    expect(keywords, containsAll(['class', 'def', 'self', 'return']));
    expect(_tokensOf(code, 'python', CodeTokenKind.number).map((t) => t.text), ['42']);
  });

  test('Rust 生命周期 &\'a 不当成字符串', () {
    const code = "fn f<'a>(x: &'a str) -> &'a str { x }";
    final strings = _tokensOf(code, 'rust', CodeTokenKind.string);
    expect(strings, isEmpty);
    expect(_concat(highlightCode(code, 'rust')), code);
  });

  test('HTML：标签名与属性名、属性值、注释分开', () {
    const code = '<!-- c --><a href="/x" class=\'btn\'>链接</a>';
    final comments = _tokensOf(code, 'html', CodeTokenKind.comment).map((t) => t.text);
    final keywords = _tokensOf(code, 'html', CodeTokenKind.keyword).map((t) => t.text);
    final attrs = _tokensOf(code, 'html', CodeTokenKind.type).map((t) => t.text);
    final strings = _tokensOf(code, 'html', CodeTokenKind.string).map((t) => t.text);
    expect(comments, ['<!-- c -->']);
    expect(keywords, containsAll(['<a', '</a']));
    expect(attrs, containsAll(['href', 'class']));
    expect(strings, ['"/x"', "'btn'"]);
  });

  test('CSS：#ff8800 算数字不算注释', () {
    const code = '.btn { color: #ff8800; }';
    final numbers = _tokensOf(code, 'css', CodeTokenKind.number).map((t) => t.text);
    expect(numbers, contains('#ff8800'));
    expect(_tokensOf(code, 'css', CodeTokenKind.comment), isEmpty);
  });

  test('Shell：\$PATH 变量与 # 注释', () {
    const code = '# c\necho "\$PATH" \$HOME';
    final comments = _tokensOf(code, 'shell', CodeTokenKind.comment).map((t) => t.text);
    final types = _tokensOf(code, 'shell', CodeTokenKind.type).map((t) => t.text);
    final strings = _tokensOf(code, 'shell', CodeTokenKind.string).map((t) => t.text);
    expect(comments, ['# c']);
    expect(types, contains('\$HOME'));
    expect(strings, ['"\$PATH"']);
  });

  test('SQL 关键字大小写不敏感', () {
    const code = 'select id from users where active = true';
    final keywords =
        _tokensOf(code, 'sql', CodeTokenKind.keyword).map((t) => t.text.toLowerCase());
    expect(keywords, containsAll(['select', 'from', 'where', 'true']));
  });

  test('JSON：布尔/null 是关键字，键名是字符串', () {
    const code = '{"a": true, "b": null, "c": 12}';
    final keywords = _tokensOf(code, 'json', CodeTokenKind.keyword).map((t) => t.text);
    final strings = _tokensOf(code, 'json', CodeTokenKind.string).map((t) => t.text);
    expect(keywords, containsAll(['true', 'null']));
    expect(strings, containsAll(['"a"', '"b"', '"c"']));
    expect(_tokensOf(code, 'json', CodeTokenKind.number).map((t) => t.text), ['12']);
  });

  test('未闭合引号不会吞掉后面所有代码', () {
    const code = 'a = 1\nb = "没闭合\nc = 2';
    final tokens = highlightCode(code, 'python');
    expect(_concat(tokens), code);
    final numbers = tokens
        .where((t) => t.kind == CodeTokenKind.number)
        .map((t) => t.text)
        .toList();
    expect(numbers, ['1', '2']);
    expect(tokens.where((t) => t.kind == CodeTokenKind.string), isEmpty);
  });

  test('长代码性能不成问题（单遍扫描）', () {
    final code = List.generate(2000, (i) => 'final x$i = "value \$i"; // c\$i').join('\n');
    final sw = Stopwatch()..start();
    final tokens = highlightCode(code, 'dart');
    sw.stop();
    expect(_concat(tokens), code);
    expect(sw.elapsedMilliseconds, lessThan(2000));
  });
}
