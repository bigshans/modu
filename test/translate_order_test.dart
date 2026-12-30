import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/models.dart';
import 'package:modu/services/translation.dart';

/// 让第一个包最慢：没有排序的话，后面的段落会先冒出来
class _SlowFirstEngine implements TranslationEngine {
  final List<String> calls = [];

  @override
  String get id => 'slow-first';

  @override
  String get name => 'slow-first';

  @override
  Future<String> translate(String text, {required String target, String? source}) async {
    calls.add(text);
    if (text.startsWith('paragraph 1 ')) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    return text.split(RegExp(r'\n\s*\n')).map((p) => '译:$p').join('\n\n');
  }
}

void main() {
  test('阅读页：并发的后几包先回来，译文也必须按段落顺序填', () async {
    final blocks = [
      for (var i = 0; i < 18; i++)
        Block(
          kind: BlockKind.paragraph,
          html: '<p>paragraph ${i + 1} body text</p>',
          text: 'paragraph ${i + 1} body text',
        ),
    ];

    final engine = _SlowFirstEngine();
    final service = TranslationService(engine: engine);
    final emitted = <int>[];

    final result = await service.translateBlocks(
      articleId: 1,
      blocks: blocks,
      target: 'zh-CN',
      loadCache: () async => {},
      saveCache: (i, h, t) async {},
      onBlock: (i, _) => emitted.add(i),
    );

    expect(result.length, 18);
    expect(emitted, List.generate(18, (i) => i), reason: '译文不能从中间或底部开始冒');
    expect(engine.calls.first, startsWith('paragraph 1 '));
  });

  test('阅读页：缓存的段落照旧立刻回填，不影响后面段的顺序', () async {
    final blocks = [
      for (var i = 0; i < 6; i++)
        Block(
          kind: BlockKind.paragraph,
          html: '<p>block ${i + 1} text</p>',
          text: 'block ${i + 1} text',
        ),
    ];

    final engine = _SlowFirstEngine();
    final service = TranslationService(engine: engine);
    final emitted = <int>[];

    await service.translateBlocks(
      articleId: 1,
      blocks: blocks,
      target: 'zh-CN',
      loadCache: () async => {1: '缓存过的译文'},
      saveCache: (i, h, t) async {},
      onBlock: (i, _) => emitted.add(i),
    );

    expect(emitted.first, 1, reason: '缓存的那段先出');
    expect(emitted.indexOf(0), lessThan(emitted.indexOf(2)));
    expect(emitted.indexOf(2), lessThan(emitted.indexOf(3)));
  });
}
