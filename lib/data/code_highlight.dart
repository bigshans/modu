/// 轻量代码高亮：不引第三方依赖，按语言给关键字表，再用通用词法扫描切成 token。
///
/// 设计取舍：目标不是 IDE 级准确，而是「代码块看起来有结构」——注释、字符串、
/// 数字、关键字、类型/函数名各有一档颜色。扫描严格保序，把 token 拼回去必须
/// 等于原文（测试里卡这个不变量）。
library;

enum CodeTokenKind { plain, keyword, type, function, string, comment, number, meta }

class CodeToken {
  const CodeToken(this.kind, this.text);

  final CodeTokenKind kind;
  final String text;

  @override
  String toString() => '${kind.name}(${text.replaceAll('\n', r'\n')})';
}

/// 从代码块 HTML 里猜语言：优先 `class="language-xxx"` / `lang="xxx"` /
/// `data-lang="xxx"`（Defuddle 标准化后代码块形如
/// `<pre><code class="language-dart">`）。
String? codeLanguageOf(String html) {
  for (final m in RegExp(r'''<[a-z][^>]*>''', caseSensitive: false).allMatches(html)) {
    final tag = m.group(0)!;
    final cls = RegExp(r'''class\s*=\s*["']([^"']*)["']''', caseSensitive: false)
        .firstMatch(tag)
        ?.group(1);
    if (cls != null) {
      for (final token in cls.split(RegExp(r'\s+'))) {
        final low = token.toLowerCase();
        if (low.isEmpty) continue;
        final lang = ifPrefixed(low);
        if (lang != null) return lang;
      }
    }
    final attr = RegExp(
      r'''(?:data-lang|data-language|lang|language)\s*=\s*["']([^"']*)["']''',
      caseSensitive: false,
    ).firstMatch(tag)?.group(1);
    if (attr != null) {
      final lang = _normalize(attr);
      if (lang != null) return lang;
    }
  }
  return null;
}

/// `language-dart` / `lang-py` / `brush: js` 之类的前缀剥掉后归一化。
String? ifPrefixed(String token) {
  for (final p in const [
    'language-',
    'lang-',
    'highlight-',
    'highlight-source-',
    'brush:',
    'syntax-',
  ]) {
    if (token.startsWith(p)) return _normalize(token.substring(p.length));
  }
  return null;
}

String? _normalize(String raw) {
  final s = raw.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9+#._-]'), '');
  if (s.isEmpty || s.length > 24) return null;
  return _aliases[s] ?? s;
}

const _aliases = <String, String>{
  'dart': 'dart',
  'js': 'javascript',
  'jsx': 'javascript',
  'javascript': 'javascript',
  'mjs': 'javascript',
  'cjs': 'javascript',
  'node': 'javascript',
  'ts': 'typescript',
  'tsx': 'typescript',
  'typescript': 'typescript',
  'py': 'python',
  'py3': 'python',
  'python': 'python',
  'python3': 'python',
  'java': 'java',
  'kt': 'kotlin',
  'kts': 'kotlin',
  'kotlin': 'kotlin',
  'swift': 'swift',
  'go': 'go',
  'golang': 'go',
  'rs': 'rust',
  'rust': 'rust',
  'c': 'c',
  'h': 'c',
  'cc': 'cpp',
  'cpp': 'cpp',
  'c++': 'cpp',
  'cxx': 'cpp',
  'hpp': 'cpp',
  'hh': 'cpp',
  'objc': 'cpp',
  'objective-c': 'cpp',
  'cs': 'csharp',
  'csharp': 'csharp',
  'c#': 'csharp',
  'rb': 'ruby',
  'ruby': 'ruby',
  'php': 'php',
  'sh': 'shell',
  'bash': 'shell',
  'zsh': 'shell',
  'shell': 'shell',
  'console': 'shell',
  'shellsession': 'shell',
  'sql': 'sql',
  'mysql': 'sql',
  'postgres': 'sql',
  'postgresql': 'sql',
  'sqlite': 'sql',
  'json': 'json',
  'jsonc': 'json',
  'json5': 'json',
  'yaml': 'yaml',
  'yml': 'yaml',
  'html': 'markup',
  'htm': 'markup',
  'xml': 'markup',
  'xhtml': 'markup',
  'svg': 'markup',
  'vue': 'markup',
  'svelte': 'markup',
  'css': 'css',
  'scss': 'css',
  'sass': 'css',
  'less': 'css',
};

class _Lang {
  const _Lang({
    this.keywords = const <String>{},
    this.ci = false,
    this.lineComments = const ['//'],
    this.hashComment = false,
    this.blockComment = true,
    this.triple = false,
    this.backtick = false,
    this.types = true,
    this.annotations = true,
    this.preprocessor = false,
    this.dollarVars = false,
    this.hexColor = false,
    this.markup = false,
    this.shortChar = false,
  });

  final Set<String> keywords;

  /// 关键字大小写不敏感（SQL）
  final bool ci;
  final List<String> lineComments;

  /// `#` 开头到行尾是注释（python/shell/yaml/ruby/php）
  final bool hashComment;
  final bool blockComment;

  /// `"""` / `'''` 多行字符串
  final bool triple;

  /// 反引号字符串（JS 模板串、Go 原始串）
  final bool backtick;

  /// 首字母大写算类型名
  final bool types;

  /// `@foo` 算注解/装饰器
  final bool annotations;

  /// `#include` 这类预处理指令
  final bool preprocessor;

  /// `$var` 变量（shell/php）
  final bool dollarVars;

  /// `#fff` 颜色值（CSS）
  final bool hexColor;

  /// HTML/XML 标签模式
  final bool markup;

  /// 单引号只当短字符字面量（Rust 的 `&'a` 生命周期不能吞成字符串）
  final bool shortChar;

  Iterable<String> get linePrefixes => [
        ...lineComments,
        if (hashComment) '#',
      ];

  bool isKeyword(String word) => ci
      ? keywords.contains(word.toUpperCase())
      : keywords.contains(word);
}

const _dart = {
  'abstract', 'as', 'assert', 'async', 'await', 'base', 'break', 'case', 'catch',
  'class', 'const', 'continue', 'covariant', 'default', 'deferred', 'do', 'dynamic',
  'else', 'enum', 'export', 'extends', 'extension', 'external', 'factory', 'false',
  'final', 'finally', 'for', 'Function', 'get', 'hide', 'if', 'implements', 'import',
  'in', 'interface', 'is', 'late', 'library', 'mixin', 'new', 'null', 'on', 'operator',
  'part', 'required', 'rethrow', 'return', 'sealed', 'set', 'show', 'static', 'super',
  'switch', 'sync', 'this', 'throw', 'true', 'try', 'typedef', 'var', 'void', 'when',
  'while', 'with', 'yield',
};

const _js = {
  'as', 'async', 'await', 'break', 'case', 'catch', 'class', 'const', 'continue',
  'debugger', 'default', 'delete', 'do', 'else', 'enum', 'export', 'extends', 'false',
  'finally', 'for', 'from', 'function', 'get', 'if', 'implements', 'import', 'in',
  'instanceof', 'interface', 'let', 'new', 'null', 'of', 'package', 'private',
  'protected', 'public', 'readonly', 'return', 'satisfies', 'set', 'static', 'super',
  'switch', 'this', 'throw', 'true', 'try', 'typeof', 'undefined', 'var', 'void',
  'while', 'with', 'yield', 'namespace', 'declare', 'abstract', 'keyof', 'infer', 'is',
  'asserts', 'module', 'require', 'type',
};

const _python = {
  'False', 'None', 'True', 'and', 'as', 'assert', 'async', 'await', 'break', 'class',
  'continue', 'def', 'del', 'elif', 'else', 'except', 'finally', 'for', 'from',
  'global', 'if', 'import', 'in', 'is', 'lambda', 'nonlocal', 'not', 'or', 'pass',
  'raise', 'return', 'try', 'while', 'with', 'yield', 'match', 'case', 'self', 'cls',
};

const _java = {
  'abstract', 'assert', 'break', 'case', 'catch', 'class', 'const', 'continue',
  'default', 'do', 'else', 'enum', 'extends', 'final', 'finally', 'for', 'goto', 'if',
  'implements', 'import', 'instanceof', 'interface', 'native', 'new', 'package',
  'private', 'protected', 'public', 'return', 'static', 'strictfp', 'super', 'switch',
  'synchronized', 'this', 'throw', 'throws', 'transient', 'try', 'volatile', 'while',
  'var', 'yield', 'record', 'sealed', 'permits', 'true', 'false', 'null',
};

const _kotlin = {
  'abstract', 'actual', 'annotation', 'as', 'break', 'by', 'catch', 'class', 'companion',
  'const', 'constructor', 'continue', 'crossinline', 'data', 'dynamic', 'else', 'enum',
  'expect', 'external', 'false', 'final', 'finally', 'for', 'fun', 'get', 'if', 'import',
  'in', 'infix', 'init', 'inline', 'inner', 'interface', 'internal', 'is', 'lateinit',
  'noinline', 'null', 'object', 'open', 'operator', 'out', 'override', 'package',
  'private', 'protected', 'public', 'reified', 'return', 'sealed', 'set', 'super',
  'suspend', 'tailrec', 'this', 'throw', 'true', 'try', 'typealias', 'typeof', 'val',
  'var', 'vararg', 'when', 'where', 'while',
};

const _swift = {
  'Any', 'Self', 'actor', 'as', 'associatedtype', 'async', 'await', 'break', 'case',
  'catch', 'class', 'continue', 'default', 'defer', 'deinit', 'do', 'else', 'enum',
  'extension', 'fallthrough', 'false', 'fileprivate', 'final', 'for', 'func', 'get',
  'guard', 'if', 'import', 'in', 'indirect', 'init', 'inout', 'internal', 'is', 'lazy',
  'let', 'mutating', 'nil', 'nonisolated', 'nonmutating', 'open', 'operator', 'override',
  'private', 'protocol', 'public', 'repeat', 'required', 'rethrows', 'return', 'self',
  'set', 'some', 'static', 'struct', 'subscript', 'super', 'switch', 'throw', 'throws',
  'true', 'try', 'typealias', 'unowned', 'var', 'weak', 'where', 'while', 'yield',
};

const _go = {
  'break', 'case', 'chan', 'const', 'continue', 'default', 'defer', 'else',
  'fallthrough', 'for', 'func', 'go', 'goto', 'if', 'import', 'interface', 'map',
  'package', 'range', 'return', 'select', 'struct', 'switch', 'type', 'var', 'true',
  'false', 'nil', 'iota',
};

const _rust = {
  'as', 'async', 'await', 'break', 'const', 'continue', 'crate', 'dyn', 'else', 'enum',
  'extern', 'false', 'fn', 'for', 'if', 'impl', 'in', 'let', 'loop', 'match', 'mod',
  'move', 'mut', 'pub', 'ref', 'return', 'self', 'Self', 'static', 'struct', 'super',
  'trait', 'true', 'type', 'unsafe', 'use', 'where', 'while', 'yield', 'union',
  'macro_rules',
};

const _c = {
  'auto', 'bool', 'break', 'case', 'catch', 'char', 'class', 'const', 'constexpr',
  'continue', 'default', 'delete', 'do', 'double', 'else', 'enum', 'explicit', 'export',
  'extern', 'false', 'float', 'for', 'friend', 'goto', 'if', 'inline', 'int', 'long',
  'mutable', 'namespace', 'new', 'noexcept', 'nullptr', 'operator', 'private',
  'protected', 'public', 'return', 'short', 'signed', 'sizeof', 'static', 'struct',
  'switch', 'template', 'this', 'throw', 'true', 'try', 'typedef', 'typename', 'union',
  'unsigned', 'using', 'virtual', 'void', 'volatile', 'while',
};

const _csharp = {
  'abstract', 'as', 'async', 'await', 'base', 'bool', 'break', 'byte', 'case', 'catch',
  'char', 'checked', 'class', 'const', 'continue', 'decimal', 'default', 'delegate',
  'do', 'double', 'dynamic', 'else', 'enum', 'event', 'explicit', 'extern', 'false',
  'finally', 'fixed', 'float', 'for', 'foreach', 'get', 'goto', 'if', 'implicit', 'in',
  'int', 'interface', 'internal', 'is', 'lock', 'long', 'namespace', 'new', 'null',
  'object', 'operator', 'out', 'override', 'params', 'partial', 'private', 'protected',
  'public', 'readonly', 'record', 'ref', 'required', 'return', 'sbyte', 'sealed', 'set',
  'short', 'sizeof', 'stackalloc', 'static', 'string', 'struct', 'switch', 'this',
  'throw', 'true', 'try', 'typeof', 'uint', 'ulong', 'unchecked', 'unsafe', 'ushort',
  'using', 'var', 'virtual', 'void', 'volatile', 'when', 'where', 'while', 'with',
  'yield',
};

const _ruby = {
  'alias', 'and', 'begin', 'break', 'case', 'class', 'def', 'defined?', 'do', 'else',
  'elsif', 'end', 'ensure', 'false', 'for', 'if', 'in', 'module', 'next', 'nil', 'not',
  'or', 'redo', 'rescue', 'retry', 'return', 'self', 'super', 'then', 'true', 'undef',
  'unless', 'until', 'when', 'while', 'yield', 'require', 'require_relative',
};

const _php = {
  'abstract', 'and', 'array', 'as', 'break', 'callable', 'case', 'catch', 'class',
  'clone', 'const', 'continue', 'declare', 'default', 'die', 'do', 'echo', 'else',
  'elseif', 'empty', 'extends', 'final', 'finally', 'fn', 'for', 'foreach', 'function',
  'global', 'goto', 'if', 'implements', 'include', 'include_once', 'instanceof',
  'interface', 'isset', 'list', 'match', 'namespace', 'new', 'or', 'print', 'private',
  'protected', 'public', 'readonly', 'require', 'require_once', 'return', 'static',
  'switch', 'throw', 'trait', 'try', 'unset', 'use', 'var', 'while', 'xor', 'yield',
  'true', 'false', 'null', 'self', 'parent',
};

const _shell = {
  'if', 'then', 'else', 'elif', 'fi', 'for', 'while', 'until', 'do', 'done', 'case',
  'esac', 'in', 'function', 'select', 'time', 'return', 'break', 'continue', 'exit',
  'local', 'export', 'readonly', 'declare', 'typeset', 'unset', 'shift', 'source',
  'eval', 'exec', 'set', 'test', 'true', 'false', 'echo', 'printf', 'cd', 'pwd', 'read',
  'trap', 'wait', 'kill', 'alias', 'unalias', 'type', 'command', 'builtin',
};

const _sql = {
  'TRUE', 'FALSE', 'SELECT', 'FROM', 'WHERE', 'INSERT', 'INTO', 'VALUES', 'UPDATE', 'SET', 'DELETE',
  'CREATE', 'TABLE', 'ALTER', 'DROP', 'INDEX', 'VIEW', 'JOIN', 'LEFT', 'RIGHT', 'INNER',
  'OUTER', 'ON', 'AS', 'AND', 'OR', 'NOT', 'NULL', 'IS', 'IN', 'LIKE', 'BETWEEN',
  'ORDER', 'BY', 'GROUP', 'HAVING', 'LIMIT', 'OFFSET', 'UNION', 'ALL', 'DISTINCT',
  'CASE', 'WHEN', 'THEN', 'ELSE', 'END', 'PRIMARY', 'KEY', 'FOREIGN', 'REFERENCES',
  'DEFAULT', 'CONSTRAINT', 'UNIQUE', 'CHECK', 'EXISTS', 'IF', 'REPLACE', 'TRUNCATE',
  'BEGIN', 'COMMIT', 'ROLLBACK', 'WITH', 'RETURNING', 'ASC', 'DESC', 'INT', 'INTEGER',
  'TEXT', 'VARCHAR', 'BOOLEAN', 'NUMERIC', 'TIMESTAMP', 'DATE',
};

const _json = {'true', 'false', 'null'};

const _generic = {
  'if', 'else', 'elif', 'for', 'while', 'do', 'return', 'break', 'continue', 'switch',
  'case', 'default', 'try', 'catch', 'finally', 'throw', 'class', 'struct', 'enum',
  'interface', 'trait', 'impl', 'function', 'func', 'def', 'fn', 'fun', 'import',
  'export', 'from', 'as', 'in', 'is', 'not', 'and', 'or', 'new', 'this', 'self',
  'super', 'public', 'private', 'protected', 'static', 'const', 'let', 'var', 'val',
  'final', 'void', 'int', 'float', 'double', 'string', 'bool', 'char', 'long', 'short',
  'unsigned', 'true', 'false', 'null', 'nil', 'None', 'True', 'False', 'undefined',
  'async', 'await', 'yield', 'match', 'when', 'end', 'then', 'fi', 'done', 'echo',
  'type', 'package', 'module', 'namespace', 'using', 'sizeof', 'typeof', 'instanceof',
};

const _langs = <String, _Lang>{
  'dart': _Lang(keywords: _dart, triple: true),
  'javascript': _Lang(
    keywords: _js,
    triple: true,
    backtick: true,
    lineComments: ['//'],
  ),
  'typescript': _Lang(
    keywords: _js,
    triple: true,
    backtick: true,
    lineComments: ['//'],
  ),
  'python': _Lang(
    keywords: _python,
    lineComments: [],
    hashComment: true,
    types: false,
    triple: true,
  ),
  'java': _Lang(keywords: _java, triple: true),
  'kotlin': _Lang(keywords: _kotlin, triple: true),
  'swift': _Lang(keywords: _swift, triple: true),
  'go': _Lang(keywords: _go, backtick: true),
  'rust': _Lang(keywords: _rust, shortChar: true),
  'c': _Lang(keywords: _c, preprocessor: true),
  'cpp': _Lang(keywords: _c, preprocessor: true),
  'csharp': _Lang(keywords: _csharp, preprocessor: true, triple: true),
  'ruby': _Lang(
    keywords: _ruby,
    lineComments: [],
    hashComment: true,
    types: false,
    dollarVars: true,
  ),
  'php': _Lang(
    keywords: _php,
    lineComments: ['//'],
    hashComment: true,
    dollarVars: true,
  ),
  'shell': _Lang(
    keywords: _shell,
    lineComments: [],
    hashComment: true,
    blockComment: false,
    types: false,
    annotations: false,
    dollarVars: true,
  ),
  'sql': _Lang(
    keywords: _sql,
    ci: true,
    lineComments: ['--'],
    blockComment: true,
    types: false,
    annotations: false,
  ),
  'json': _Lang(
    keywords: _json,
    lineComments: [],
    blockComment: false,
    types: false,
    annotations: false,
  ),
  'yaml': _Lang(
    keywords: {'true', 'false', 'null', 'yes', 'no'},
    lineComments: [],
    hashComment: true,
    blockComment: false,
    types: false,
    annotations: false,
  ),
  'css': _Lang(
    keywords: {},
    lineComments: [],
    blockComment: true,
    types: false,
    hexColor: true,
  ),
  'markup': _Lang(keywords: {}, markup: true),
  'html': _Lang(keywords: {}, markup: true),
  'xml': _Lang(keywords: {}, markup: true),
};

const _fallback = _Lang(
  keywords: _generic,
  hashComment: true,
  triple: true,
  backtick: true,
);

/// 把代码切成 token 序列。无论语言认不认识，拼回去必须等于 [code]。
List<CodeToken> highlightCode(String code, String? language) {
  final key = language == null ? null : _canonical(language);
  final lang = (key == null ? null : _langs[key]) ?? _fallback;
  final out = <CodeToken>[];
  final plain = StringBuffer();

  void flush() {
    if (plain.isEmpty) return;
    out.add(CodeToken(CodeTokenKind.plain, plain.toString()));
    plain.clear();
  }

  void add(CodeTokenKind kind, String text) {
    if (text.isEmpty) return;
    flush();
    out.add(CodeToken(kind, text));
  }

  final s = code;
  final n = s.length;
  var i = 0;

  while (i < n) {
    final c = s[i];

    if (lang.markup) {
      final next = _markupStep(s, i, lang, add, plain);
      if (next > i) {
        i = next;
        continue;
      }
    }

    // 行注释
    String? linePrefix;
    for (final p in lang.linePrefixes) {
      if (s.startsWith(p, i)) {
        linePrefix = p;
        break;
      }
    }
    if (linePrefix != null) {
      var end = s.indexOf('\n', i);
      if (end < 0) end = n;
      add(CodeTokenKind.comment, s.substring(i, end));
      i = end;
      continue;
    }

    // 块注释
    if (lang.blockComment && s.startsWith('/*', i)) {
      final close = s.indexOf('*/', i + 2);
      final end = close < 0 ? n : close + 2;
      add(CodeTokenKind.comment, s.substring(i, end));
      i = end;
      continue;
    }

    // #include 之类的预处理指令
    if (lang.preprocessor && c == '#') {
      var end = s.indexOf('\n', i);
      if (end < 0) end = n;
      add(CodeTokenKind.meta, s.substring(i, end));
      i = end;
      continue;
    }

    // 字符串
    final strLen = _readString(s, i, lang);
    if (strLen != null) {
      add(CodeTokenKind.string, s.substring(i, i + strLen));
      i += strLen;
      continue;
    }

    // CSS 颜色值 #fff / #aabbcc
    if (lang.hexColor && c == '#' && i + 1 < n && _isHex(s.codeUnitAt(i + 1))) {
      var j = i + 1;
      while (j < n && _isHex(s.codeUnitAt(j))) {
        j++;
      }
      add(CodeTokenKind.number, s.substring(i, j));
      i = j;
      continue;
    }

    // @注解 / 装饰器
    if (lang.annotations &&
        c == '@' &&
        i + 1 < n &&
        _isIdentStart(s.codeUnitAt(i + 1))) {
      var j = i + 1;
      while (j < n && _isIdentPart(s.codeUnitAt(j))) {
        j++;
      }
      add(CodeTokenKind.meta, s.substring(i, j));
      i = j;
      continue;
    }

    // $ 变量（shell/php/ruby）
    if (lang.dollarVars &&
        c == r'$' &&
        i + 1 < n &&
        _isIdentStart(s.codeUnitAt(i + 1))) {
      var j = i + 1;
      while (j < n && _isIdentPart(s.codeUnitAt(j))) {
        j++;
      }
      add(CodeTokenKind.type, s.substring(i, j));
      i = j;
      continue;
    }

    // 数字
    if (_isDigit(s.codeUnitAt(i)) ||
        (c == '.' && i + 1 < n && _isDigit(s.codeUnitAt(i + 1)))) {
      final len = _readNumber(s, i);
      add(CodeTokenKind.number, s.substring(i, i + len));
      i += len;
      continue;
    }

    // 标识符
    final u = s.codeUnitAt(i);
    if (_isIdentStart(u)) {
      var j = i + 1;
      while (j < n && _isIdentPart(s.codeUnitAt(j))) {
        j++;
      }
      final word = s.substring(i, j);
      CodeTokenKind? kind;
      if (lang.isKeyword(word)) {
        kind = CodeTokenKind.keyword;
      } else if (lang.types && _isUpper(word.codeUnitAt(0))) {
        kind = CodeTokenKind.type;
      } else {
        // 后面紧跟 '(' 视为函数名（中间允许空格）
        var k = j;
        while (k < n && (s[k] == ' ' || s[k] == '\t')) {
          k++;
        }
        if (k < n && s[k] == '(') kind = CodeTokenKind.function;
      }
      if (kind != null) {
        add(kind, word);
      } else {
        plain.write(word);
      }
      i = j;
      continue;
    }

    plain.write(c);
    i++;
  }

  flush();
  return out;
}

/// HTML/XML：标签名、属性名、属性值、注释分开上色。返回新的下标；
/// 不认识的字符原样写进 plain 并返回 0 表示交给主循环。
int _markupStep(
  String s,
  int i,
  _Lang lang,
  void Function(CodeTokenKind, String) add,
  StringBuffer plain,
) {
  final n = s.length;
  if (s.startsWith('<!--', i)) {
    final close = s.indexOf('-->', i + 4);
    final end = close < 0 ? n : close + 3;
    add(CodeTokenKind.comment, s.substring(i, end));
    return end;
  }
  if (s.startsWith('<!', i) || s.startsWith('<?', i)) {
    final close = s.indexOf('>', i + 2);
    final end = close < 0 ? n : close + 1;
    add(CodeTokenKind.meta, s.substring(i, end));
    return end;
  }
  if (s[i] != '<') return i;
  if (i + 1 >= n) return i;
  final first = s.codeUnitAt(i + 1);
  if (!(first == 0x2F /* / */ || _isIdentStart(first))) return i;

  var j = i + 1;
  if (s[j] == '/') j++;
  final nameStart = j;
  while (j < n &&
      (_isIdentPart(s.codeUnitAt(j)) || s[j] == '-' || s[j] == ':')) {
    j++;
  }
  if (j == nameStart) return i;
  add(CodeTokenKind.keyword, s.substring(i, j));

  // 标签内：属性名 -> type，引号值 -> string，其余原样
  while (j < n) {
    final c = s[j];
    if (c == '>') {
      plain.write(c);
      j++;
      break;
    }
    if (c == '"' || c == "'") {
      final end = _quoteEnd(s, j + 1, c, multiLine: false);
      if (end > 0) {
        add(CodeTokenKind.string, s.substring(j, end));
        j = end;
      } else {
        plain.write(c);
        j++;
      }
      continue;
    }
    final u = s.codeUnitAt(j);
    if (_isIdentStart(u)) {
      var k = j + 1;
      while (k < n &&
          (_isIdentPart(s.codeUnitAt(k)) || s[k] == '-' || s[k] == ':')) {
        k++;
      }
      add(CodeTokenKind.type, s.substring(j, k));
      j = k;
      continue;
    }
    plain.write(c);
    j++;
  }
  return j;
}

int? _readString(String s, int i, _Lang lang) {
  final n = s.length;
  final c = s[i];

  // 三引号多行串
  if (lang.triple && (s.startsWith('"""', i) || s.startsWith("'''", i))) {
    final q = s.substring(i, i + 3);
    var j = i + 3;
    while (j < n) {
      if (s.startsWith(q, j)) return j + 3 - i;
      if (s[j] == r'\' && j + 1 < n) {
        j += 2;
        continue;
      }
      j++;
    }
    return n - i;
  }

  final isDouble = c == '"';
  final isSingle = c == "'";
  final isBacktick = lang.backtick && c == '`';
  if (!isDouble && !isSingle && !isBacktick) return null;

  // 单引号只认短字符字面量：'a' / '\n' / '\u{1F600}'，
  // 否则 'a 这种是 Rust 生命周期，交给普通字符处理。
  if (lang.shortChar && isSingle) {
    if (i + 2 < n && s[i + 1] != r'\' && s[i + 2] == "'") return 3;
    if (i + 1 < n && s[i + 1] == r'\') {
      final end = _quoteEnd(s, i + 1, c, multiLine: false);
      if (end > 0 && end - i <= 12) return end - i;
    }
    return null;
  }

  // 反引号（JS 模板串 / Go 原始串）可以跨行；引号串只能在行内闭合，
  // 一行内找不到闭合引号（没收尾、或 Rust 生命周期 &'a）就按普通字符处理。
  if (isBacktick) {
    final end = _quoteEnd(s, i + 1, c, multiLine: true);
    return end - i;
  }
  final end = _quoteEnd(s, i + 1, c, multiLine: false);
  if (end < 0) return null;
  return end - i;
}

/// 返回引号闭合后的下标（不含任何截断）。[multiLine] 为 false 时遇到换行返回 -1。
int _quoteEnd(String s, int from, String quote, {required bool multiLine}) {
  final n = s.length;
  var j = from;
  while (j < n) {
    final ch = s[j];
    if (ch == r'\' && j + 1 < n) {
      j += 2;
      continue;
    }
    if (ch == quote) return j + 1;
    if (ch == '\n' && !multiLine) return -1;
    j++;
  }
  return multiLine ? n : -1;
}

int _readNumber(String s, int i) {
  final n = s.length;
  var j = i;
  if (s[j] == '0' &&
      j + 1 < n &&
      const ['x', 'X', 'b', 'B', 'o', 'O'].contains(s[j + 1])) {
    final hex = s[j + 1] == 'x' || s[j + 1] == 'X';
    j += 2;
    while (j < n &&
        (hex ? _isHex(s.codeUnitAt(j)) : _isDigit(s.codeUnitAt(j)) || s[j] == '_')) {
      j++;
    }
    return j - i;
  }
  while (j < n &&
      (_isDigit(s.codeUnitAt(j)) || s[j] == '_')) {
    j++;
  }
  if (j + 1 < n && s[j] == '.' && _isDigit(s.codeUnitAt(j + 1))) {
    j++;
    while (j < n && (_isDigit(s.codeUnitAt(j)) || s[j] == '_')) {
      j++;
    }
  }
  if (j < n && (s[j] == 'e' || s[j] == 'E')) {
    var k = j + 1;
    if (k < n && (s[k] == '+' || s[k] == '-')) k++;
    if (k < n && _isDigit(s.codeUnitAt(k))) {
      j = k;
      while (j < n && _isDigit(s.codeUnitAt(j))) {
        j++;
      }
    }
  }
  while (j < n && 'fFlLuUdD'.contains(s[j])) {
    j++;
  }
  return j - i;
}

String? _canonical(String language) => _normalize(language);

bool _isDigit(int u) => u >= 0x30 && u <= 0x39;

bool _isHex(int u) =>
    _isDigit(u) || (u >= 0x41 && u <= 0x46) || (u >= 0x61 && u <= 0x66);

bool _isUpper(int u) => u >= 0x41 && u <= 0x5A;

bool _isIdentStart(int u) =>
    (u >= 0x41 && u <= 0x5A) ||
    (u >= 0x61 && u <= 0x7A) ||
    u == 0x5F ||
    u == 0x24;

bool _isIdentPart(int u) => _isIdentStart(u) || _isDigit(u);
