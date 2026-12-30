import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/data/extractor.dart';
import 'package:modu/data/feed_parser.dart';
import 'package:modu/data/readability.dart';
import 'package:modu/services/net.dart';
import 'package:modu/services/translation.dart';

/// 真网络冒烟：只用来人工验证，不进常规回归
void main() {
  test('sspai feed + 抓正文 + 谷歌翻译', () async {
    Net.setUserAgent(kUserAgent);
    Net.setProxy(const String.fromEnvironment('proxy', defaultValue: '127.0.0.1:1080'));
    // 本地代理偶发 TLS 握手失败，重试几次再算失败
    String res = '';
    for (var i = 0; i < 3; i++) {
      try {
        res = await ArticleFetcher.fetchHtml('https://sspai.com/feed');
        break;
      } catch (e) {
        if (i == 2) rethrow;
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    }
    final feed = parseFeed(res, 'https://sspai.com/feed');
    debugPrint('FEED: ${feed.title} items=${feed.items.length}');
    expect(feed.items, isNotEmpty);

    final item = feed.items.first;
    debugPrint('ITEM: ${item.title} -> ${item.url}');

    ExtractedArticle? fetched;
    for (var i = 0; i < 3; i++) {
      try {
        fetched = await ArticleFetcher.fetchAndExtract(item.url!);
        break;
      } catch (e) {
        if (i == 2) rethrow;
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    }
    final article = fetched!;
    debugPrint('TITLE: ${article.title}  blocks=${article.blocks.length} chars=${article.charCount}');
    for (final b in article.blocks.take(6)) {
      debugPrint('  [${b.kind}] ${b.text.runes.take(60).map(String.fromCharCode).join()}');
    }
    expect(article.blocks.length, greaterThan(3));

    final engine = GoogleEngine();
    final sample = article.blocks.where((b) => b.translatable).take(2).toList();
    for (final b in sample) {
      String? t;
      for (var i = 0; i < 3 && t == null; i++) {
        try {
          t = await engine.translate(b.text, target: 'zh-CN');
        } catch (_) {
          if (i == 2) rethrow;
          await Future<void>.delayed(const Duration(seconds: 2));
        }
      }
      debugPrint('TR: ${t!.runes.take(60).map(String.fromCharCode).join()}');
      expect(t, isNotEmpty);
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('英译中真的走到网络', () async {
    Net.setUserAgent(kUserAgent);
    Net.setProxy(const String.fromEnvironment('proxy', defaultValue: '127.0.0.1:1080'));
    // 本地代理偶发握手失败，重试几次
    String? t;
    for (var i = 0; i < 3 && t == null; i++) {
      try {
        t = await GoogleEngine().translate(
          'Rust is a systems programming language focused on safety and performance.',
          target: 'zh-CN',
        );
      } catch (_) {
        if (i == 2) rethrow;
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    }
    debugPrint('EN->ZH: $t');
    expect(RegExp(r'[\u4e00-\u9fff]').hasMatch(t!), isTrue);
  }, timeout: const Timeout(Duration(minutes: 1)));
}
