import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../services/net.dart';

/// 支持「代理失败自动回落直连」的图片 Provider。
///
/// 内置的 `NetworkImage` 只能走全局 HttpClient（也就是要么走代理要么直连），
/// 而国内图床经常被代理拖死、境外图床又必须走代理。这里用 [Net.fetchBytes]
/// 拿字节，复用和抓订阅同一套换路逻辑。
@immutable
class AdaptiveImage extends ImageProvider<AdaptiveImage> {
  const AdaptiveImage(
    this.url, {
    this.headers = const {},
    this.scale = 1.0,
  });

  final String url;
  final Map<String, String> headers;
  final double scale;

  @override
  Future<AdaptiveImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<AdaptiveImage>(this);

  @override
  ImageStreamCompleter loadImage(AdaptiveImage key, ImageDecoderCallback decode) {
    return MultiFrameImageStreamCompleter(
      codec: _load(key, decode),
      scale: key.scale,
      debugLabel: key.url,
      informationCollector: () => <DiagnosticsNode>[
        DiagnosticsProperty<AdaptiveImage>('Image provider', this),
      ],
    );
  }

  Future<ui.Codec> _load(AdaptiveImage key, ImageDecoderCallback decode) async {
    final bytes = await Net.fetchBytes(Uri.parse(key.url), headers: key.headers);
    if (bytes.isEmpty) {
      throw StateError('图片内容为空：${key.url}');
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buffer);
  }

  @override
  bool operator ==(Object other) =>
      other is AdaptiveImage &&
      other.url == url &&
      other.scale == scale &&
      mapEquals(other.headers, headers);

  @override
  int get hashCode => Object.hash(url, scale, headers.length);

  @override
  String toString() => 'AdaptiveImage("$url")';
}
