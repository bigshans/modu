import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:modu/services/translation.dart';

void main() {
  group('MyMemory 免费翻译', () {
    test('按语言对请求并解析译文', () async {
      http.Request? seen;
      final client = MockClient((req) async {
        seen = req;
        return http.Response.bytes(
          utf8.encode(jsonEncode({
            'responseStatus': 200,
            'responseData': {'translatedText': '你好世界'},
          })),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final engine = MyMemoryEngine(client: client);
      final out = await engine.translate('Hello world', target: 'zh-CN');
      expect(out, '你好世界');
      expect(seen!.url.host, 'api.mymemory.translated.net');
      expect(seen!.url.queryParameters['q'], 'Hello world');
      expect(seen!.url.queryParameters['langpair'], 'Autodetect|zh-CN');
    });

    test('免费额度用完给出提示', () async {
      final client = MockClient((req) async => http.Response.bytes(
            utf8.encode(jsonEncode({
              'responseStatus': 429,
              'quotaFinished': true,
              'responseDetails': 'mymemory quota',
            })),
            200,
          ));
      final engine = MyMemoryEngine(client: client);
      expect(
        () => engine.translate('hello', target: 'zh-CN'),
        throwsA(isA<TranslationException>()
            .having((e) => e.message, 'message', contains('免费额度'))),
      );
    });
  });

  group('LibreTranslate', () {
    test('发送地址/Key 并解析译文', () async {
      http.Request? seen;
      final client = MockClient((req) async {
        seen = req;
        return http.Response.bytes(
          utf8.encode(jsonEncode({'translatedText': '你好世界'})),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final engine = LibreTranslateEngine(
        baseUrl: 'http://127.0.0.1:5000/',
        apiKey: 'abc',
        client: client,
      );
      final out = await engine.translate('Hello world', target: 'zh-CN');
      expect(out, '你好世界');
      expect(seen!.url.toString(), 'http://127.0.0.1:5000/translate');
      final body = jsonDecode(seen!.body) as Map<String, dynamic>;
      expect(body['q'], 'Hello world');
      expect(body['source'], 'auto');
      expect(body['target'], 'zh');
      expect(body['api_key'], 'abc');
    });

    test('地址为空时明确提示', () async {
      final engine = LibreTranslateEngine(baseUrl: '', apiKey: '');
      expect(
        () => engine.translate('hello', target: 'zh-CN'),
        throwsA(isA<TranslationException>()
            .having((e) => e.message, 'message', contains('LibreTranslate'))),
      );
    });
  });
}
