import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'desktop.dart';
import 'net.dart';

/// 保存一张图片，告诉用户「存哪儿了」。
class SavedImage {
  const SavedImage({required this.location, required this.label});
  final String location;
  final String label;
}

const _imageTypes = [
  XTypeGroup(
    label: '图片',
    extensions: ['png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'ico', 'avif'],
  ),
];

const _androidChannel = MethodChannel('modu/images');

/// 取图片字节（走 Net 的换路逻辑，带 UA / Referer）
Future<Uint8List> fetchImageBytes(String url, {String? referer}) {
  return Net.fetchBytes(
    Uri.parse(url),
    headers: {if (referer != null && referer.isNotEmpty) 'Referer': referer},
  );
}

/// 从网址直接取图并保存，UI 层的常用入口
Future<SavedImage?> saveImageFromUrl(
  String url, {
  String? referer,
  String? suggestedName,
}) async {
  final bytes = await fetchImageBytes(url, referer: referer);
  return saveImageBytes(
    bytes,
    suggestedName:
        suggestedName ?? Uri.tryParse(url)?.pathSegments.lastOrNull ?? 'image',
  );
}

/// 把图片存到用户能拿到的地方。
///
/// - 桌面：弹系统保存对话框，自己挑位置；
/// - Android：写进系统相册（MediaStore，`Pictures/墨读`），相册里能直接看到；
/// - 其他移动端：写进应用文档下的 Pictures。
///
/// 用户点取消时返回 null，不算失败。
Future<SavedImage?> saveImageBytes(
  Uint8List bytes, {
  required String suggestedName,
}) async {
  if (bytes.isEmpty) throw const FormatException('图片内容是空的');

  final ext = _extensionFor(bytes);
  final name = _fileName(suggestedName, ext);

  if (isDesktop) {
    final location = await getSaveLocation(
      suggestedName: name,
      acceptedTypeGroups: _imageTypes,
    );
    if (location == null) return null;
    final file = File(location.path);
    await file.writeAsBytes(bytes, flush: true);
    return SavedImage(location: file.path, label: '已保存到 ${file.path}');
  }

  if (Platform.isAndroid) {
    final path = await _androidChannel.invokeMethod<String>('saveImage', {
      'bytes': bytes,
      'name': name,
      'mime': _mimeFor(ext),
    });
    if (path == null || path.isEmpty) throw const FileSystemException('保存失败');
    return SavedImage(location: path, label: '已保存到相册 · Pictures/墨读/$name');
  }

  final base = await getApplicationDocumentsDirectory();
  final dir = Directory(p.join(base.path, 'Pictures'));
  await dir.create(recursive: true);
  final file = _uniqueFile(dir, name);
  await file.writeAsBytes(bytes, flush: true);
  return SavedImage(location: file.path, label: '已保存到 ${file.path}');
}

File _uniqueFile(Directory dir, String name) {
  var file = File(p.join(dir.path, name));
  if (!file.existsSync()) return file;
  final stem = p.basenameWithoutExtension(name);
  final ext = p.extension(name);
  var i = 1;
  while (file.existsSync()) {
    file = File(p.join(dir.path, '$stem-$i$ext'));
    i++;
  }
  return file;
}

/// 保证有像样的文件名：网址里的 basename 常常没有扩展名，甚至带一长串查询串
String _fileName(String raw, String ext) {
  var name = raw.trim();
  if (name.contains('?')) name = name.split('?').first;
  name = Uri.decodeComponent(p.basename(name.replaceAll('\\', '/')));
  name = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
  if (name.isEmpty || name == '.' || name == '..') {
    name = 'image-${DateTime.now().millisecondsSinceEpoch}';
  }
  final current = p.extension(name).toLowerCase().replaceFirst('.', '');
  const ok = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'ico', 'avif'};
  if (!ok.contains(current)) {
    name = '$name.$ext';
  }
  return name;
}

/// 按魔数判断格式，不信 URL 后缀（图床经常返回 png 却叫 .jpg）
String _extensionFor(Uint8List b) {
  if (_startsWith(b, [0x89, 0x50, 0x4E, 0x47])) return 'png';
  if (_startsWith(b, [0xFF, 0xD8])) return 'jpg';
  if (_startsWith(b, [0x47, 0x49, 0x46])) return 'gif';
  if (_startsWith(b, [0x52, 0x49, 0x46, 0x46]) &&
      _startsWith(b.sublist(8), [0x57, 0x45, 0x42, 0x50])) {
    return 'webp';
  }
  if (_startsWith(b, [0x42, 0x4D])) return 'bmp';
  if (_startsWith(b, [0x00, 0x00, 0x01, 0x00])) return 'ico';
  return 'jpg';
}

bool _startsWith(Uint8List b, List<int> prefix) {
  if (b.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (b[i] != prefix[i]) return false;
  }
  return true;
}

String _mimeFor(String ext) => switch (ext) {
  'png' => 'image/png',
  'gif' => 'image/gif',
  'webp' => 'image/webp',
  'bmp' => 'image/bmp',
  'ico' => 'image/x-icon',
  'avif' => 'image/avif',
  _ => 'image/jpeg',
};
