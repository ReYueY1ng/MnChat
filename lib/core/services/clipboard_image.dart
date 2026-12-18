/// 从系统剪贴板读取位图（截图工具直接复制的那种，不含文件路径）。
///
/// Flutter 自带的 `Clipboard` 只有纯文本；位图需要平台插件。`pasteboard` 在
/// Android / Linux / Windows 都实现了 `image`，返回 PNG/JPEG 编码后的字节。
library;

import 'dart:typed_data';

import 'package:pasteboard/pasteboard.dart';

import '../utils/log.dart';

const String _logTag = 'Clipboard';

/// 读取剪贴板位图；没有图片或平台不支持时返回 null，绝不抛。
Future<Uint8List?> readClipboardImage() async {
  try {
    final bytes = await Pasteboard.image;
    return (bytes == null || bytes.isEmpty) ? null : bytes;
  } catch (e) {
    log.debug('read clipboard image failed: $e', tag: _logTag);
    return null;
  }
}
