import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:modu/services/share.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('桌面端分享文章：复制文章链接', () async {
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));

    final result = await shareArticle(
      title: '标题',
      url: 'https://example.com/a',
      androidOverride: false,
    );
    expect(result, ShareResult.copied);
    final set = calls.firstWhere((c) => c.method == 'Clipboard.setData');
    expect((set.arguments as Map)['text'], 'https://example.com/a');
  });

  test('桌面端没有链接时不复制', () async {
    final result = await shareArticle(
      title: '标题',
      url: '',
      androidOverride: false,
    );
    expect(result, ShareResult.noLink);
  });

  test('Android 分享文章：走系统分享并带上标题和链接', () async {
    MethodCall? seen;
    const channel = MethodChannel('modu/share');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      seen = call;
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));

    final result = await shareArticle(
      title: '文章标题',
      url: 'https://example.com/b',
      androidOverride: true,
    );
    expect(result, ShareResult.shared);
    expect(seen!.method, 'shareText');
    final args = seen!.arguments as Map;
    expect(args['subject'], '文章标题');
    expect(args['text'], '文章标题\nhttps://example.com/b');
  });
}
