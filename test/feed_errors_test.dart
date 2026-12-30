import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/feed_parser.dart';

void main() {
  test('识别反爬/人机验证页', () {
    const register = '''
<!DOCTYPE html><html><head><title>Are we human?</title></head>
<body><script src="/_labrador/pow/slow.js"></script></body></html>''';
    expect(looksLikeHtml(register), isTrue);
    expect(looksLikeBotChallenge(register), isTrue);

    expect(looksLikeBotChallenge('<html><body>Just a moment...</body></html>'), isTrue);
    expect(looksLikeBotChallenge('<html><head><title>cf-browser-verification</title></head></html>'), isTrue);

    // 正常的 HTML 页面不是挑战页
    expect(looksLikeBotChallenge('<html><body><a href="/feed">RSS</a></body></html>'), isFalse);
    // 正常 feed 不算 HTML
    expect(looksLikeHtml('<?xml version="1.0"?><rss></rss>'), isFalse);
  });

  test('错误文案直接可用（而不是 XML 解析器的原话）', () {
    expect(
      () => parseFeed('<html><body>hi</body></html>', 'https://x.com'),
      throwsA(isA<FeedFormatException>()),
    );
  });
}
