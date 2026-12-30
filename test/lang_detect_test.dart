import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/models.dart';
import 'package:modu/services/translation.dart';

/// 通过 translateBlocks 间接验证语言判定：
/// 引擎被调用了 = 认为需要翻译
class _Spy implements TranslationEngine {
  final List<String> got = [];
  @override
  String get id => 'spy';
  @override
  String get name => 'spy';
  @override
  Future<String> translate(String text, {required String target, String? source}) async {
    got.add(text);
    return '译:$text';
  }
}

Future<List<String>> run(String text, String target, {bool force = false}) async {
  final spy = _Spy();
  final service = TranslationService(engine: spy);
  await service.translateBlocks(
    articleId: 1,
    blocks: [Block(kind: BlockKind.paragraph, html: '<p>$text</p>', text: text)],
    target: target,
    loadCache: () async => {},
    saveCache: (i, h, t) async {},
    force: force,
  );
  return spy.got;
}

void main() {
  test('中文 → 中文：跳过', () async {
    expect(await run('这是一段中文内容，用来测试语言判定是否正确。', 'zh-CN'), isEmpty);
  });

  test('英文 → 中文：要翻', () async {
    expect(await run('This is an English sentence for the test.', 'zh-CN'), hasLength(1));
  });

  test('日文（含大量汉字）→ 中文：要翻，不能被当成中文跳过', () async {
    const jp = '日本語のテキストです。漢字もたくさん含まれています。今日はいい天気ですね。';
    expect(await run(jp, 'zh-CN'), hasLength(1));
  });

  test('韩文 → 中文：要翻', () async {
    expect(await run('한국어 텍스트입니다. 오늘 날씨가 좋네요.', 'zh-CN'), hasLength(1));
  });

  test('中文 → 日文：要翻', () async {
    expect(await run('这是一段中文内容，需要翻译成日语。', 'ja'), hasLength(1));
  });

  test('英文 → 英文：跳过', () async {
    expect(await run('This text is already English, no need to translate.', 'en'), isEmpty);
  });

  test('force 时无视语言判定', () async {
    expect(await run('这是中文。', 'zh-CN', force: true), hasLength(1));
  });
}
