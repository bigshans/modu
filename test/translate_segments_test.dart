import 'package:flutter_test/flutter_test.dart';
import 'package:modu/services/translation.dart';

/// 记录每次请求的内容；返回「译:」前缀，便于验证回填位置
class _Spy implements TranslationEngine {
  _Spy({this.splitParagraphs = true, this.engine});

  final bool splitParagraphs;
  final List<String> calls = [];

  /// 测试可以接管真实行为（比如让靠前的段落更慢返回）
  final Future<String> Function(String text, String target)? engine;

  @override
  String get id => 'spy';

  @override
  String get name => 'spy';

  @override
  Future<String> translate(String text, {required String target, String? source}) async {
    calls.add(text);
    final takeOver = engine;
    if (takeOver != null) return takeOver(text, target);
    final parts = text.split(RegExp(r'\n\s*\n'));
    if (!splitParagraphs) return '译:${parts.join(' ')}';
    return parts.map((p) => '译:$p').join('\n\n');
  }
}

void main() {
  test('相邻段落打包成一次请求，并按段落回填', () async {
    final spy = _Spy();
    final service = TranslationService(engine: spy);
    final out = await service.translateSegments(
      ['one paragraph', 'two paragraph', 'three paragraph'],
      target: 'zh-CN',
    );
    expect(spy.calls, hasLength(1));
    expect(spy.calls.single.contains('\n\n'), isTrue);
    expect(out, {
      0: '译:one paragraph',
      1: '译:two paragraph',
      2: '译:three paragraph',
    });
  });

  test('已经是目标语言的段落跳过，不占请求', () async {
    final spy = _Spy();
    final service = TranslationService(engine: spy);
    final out = await service.translateSegments(
      ['这是一段中文内容，不需要翻译。', 'English here.'],
      target: 'zh-CN',
    );
    expect(spy.calls, hasLength(1));
    expect(spy.calls.single, 'English here.');
    expect(out.keys, [1]);
  });

  test('相同文本只翻一次，结果回填到每一处', () async {
    final spy = _Spy();
    final service = TranslationService(engine: spy);
    final out = await service.translateSegments(
      ['Copyright', 'other text', 'Copyright'],
      target: 'zh-CN',
    );
    expect(spy.calls, hasLength(1));
    expect(spy.calls.single.split('\n\n'), ['Copyright', 'other text']);
    expect(out, {0: '译:Copyright', 2: '译:Copyright', 1: '译:other text'});
  });

  test('打包结果段落数对不上时退化成逐段', () async {
    final spy = _Spy(splitParagraphs: false);
    final service = TranslationService(engine: spy);
    final out = await service.translateSegments(
      ['first piece', 'second piece'],
      target: 'zh-CN',
    );
    expect(spy.calls, hasLength(3), reason: '一次打包失败 + 两次逐段');
    expect(out, {0: '译:first piece', 1: '译:second piece'});
  });

  test('进度回调从 0 开始，按段落计数到齐', () async {
    final spy = _Spy();
    final service = TranslationService(engine: spy);
    final progress = <int>[];
    await service.translateSegments(
      ['aaa bbb', 'ccc ddd'],
      target: 'zh-CN',
      onProgress: (done, total) {
        expect(total, 2);
        progress.add(done);
      },
    );
    expect(progress.first, 0);
    expect(progress.last, 2);
  });

  test('onSegment 拿到的是原始下标', () async {
    final spy = _Spy();
    final service = TranslationService(engine: spy);
    final got = <int, String>{};
    await service.translateSegments(
      ['这是中文', 'english one', 'english two'],
      target: 'zh-CN',
      onSegment: (i, text) => got[i] = text,
    );
    expect(got.keys.toSet(), {1, 2});
  });

  test('取消后不再继续请求', () async {
    final spy = _Spy();
    final service = TranslationService(engine: spy);
    var cancel = false;
    final out = await service.translateSegments(
      List.generate(40, (i) => 'paragraph number $i with some words'),
      target: 'zh-CN',
      isCancelled: () => cancel,
      onSegment: (_, _) => cancel = true,
    );
    expect(out.length, lessThan(40));
    expect(spy.calls.length, lessThan(40));
  });

  test('空输入不触发请求', () async {
    final spy = _Spy();
    final service = TranslationService(engine: spy);
    final out = await service.translateSegments(['', '   '], target: 'zh-CN');
    expect(out, isEmpty);
    expect(spy.calls, isEmpty);
  });

  test('并发乱序返回时，回调仍然按传入顺序（页面必须从上往下长）', () async {
    // 18 段 → 6 段一包 → 3 个包同时飞出去；第一个包故意最慢
    final texts = [for (var i = 0; i < 18; i++) 'paragraph number ${i + 1} words'];
    final spy = _Spy(
      engine: (text, target) async {
        if (text.startsWith('paragraph number 1 ')) {
          await Future<void>.delayed(const Duration(milliseconds: 150));
        }
        return text
            .split(RegExp(r'\n\s*\n'))
            .map((p) => '译:$p')
            .join('\n\n');
      },
    );
    final service = TranslationService(engine: spy);
    final order = <int>[];
    final out = await service.translateSegments(
      texts,
      target: 'zh-CN',
      onSegment: (i, _) => order.add(i),
    );

    expect(out.length, 18);
    expect(order, List.generate(18, (i) => i), reason: '慢的先排队，快的不能抢先上位');
  });

  test('中间某段失败也不卡住后面的段落', () async {
    final texts = [for (var i = 0; i < 12; i++) 'segment ${i + 1} content words'];
    final spy = _Spy(
      splitParagraphs: false, // 强制逐段，好让某一段必失败
      engine: (text, target) async {
        if (text.contains('segment 2 ')) throw TranslationException('boom');
        return '译:${text.split('\n\n').join(' ')}';
      },
    );
    final service = TranslationService(engine: spy);
    final order = <int>[];
    final out = await service.translateSegments(
      texts,
      target: 'zh-CN',
      onSegment: (i, _) => order.add(i),
    );

    expect(out.containsKey(1), isFalse, reason: '失败的那段没有译文');
    expect(order, isNot(contains(1)));
    expect(order.last, greaterThan(6), reason: '失败段之后的段落要照常吐出来');
  });
  test('失败段落通过 onFailed 报出原因，成功的仍然回调', () async {
    final spy = _Spy(
      splitParagraphs: false, // 强制逐段，好让某一段失败
      engine: (text, target) async {
        if (text.contains('bad segment')) {
          throw TranslationException('接口出错了');
        }
        return '译:${text.split('\n\n').join(' ')}';
      },
    );
    final service = TranslationService(engine: spy);
    final ok = <int>[];
    final failed = <int, Object>{};
    final out = await service.translateSegments(
      ['good one', 'bad segment', 'good two'],
      target: 'zh-CN',
      onSegment: (i, _) => ok.add(i),
      onFailed: (i, e) => failed[i] = e,
    );
    expect(ok, containsAll([0, 2]));
    expect(failed.keys, contains(1));
    expect(failed[1].toString(), contains('接口出错了'));
    expect(out.containsKey(1), isFalse);
  });

}
