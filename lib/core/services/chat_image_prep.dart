/// 发图前的本地预处理：长边缩到 [maxEdge]、按质量 [quality] 重新编码。
///
/// 为什么需要：原来点「图片」会把原图（手机拍 4-8 MB）原样上传，既慢又耗流量，
/// 而且原始 EXIF（含 GPS）随文件一起进 CDN。这里在本地先用 `package:image`
/// 解码 → 等比缩放 → 重新编码（重新编码会丢掉 EXIF），再把字节交给上传链路。
///
/// 保持原样的情形：GIF（动图解码再编码会丢帧）、已经小于阈值的图、解码失败。
/// 任何失败都退回原始字节，绝不让预处理挡住发图。
library;

import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../utils/log.dart';

/// 长边上限（像素）。1920 在手机/桌面聊天里肉眼无损，体积通常降到 1/4 以下。
const int kChatImageMaxEdge = 1920;

/// JPEG 编码质量。
const int kChatImageQuality = 85;

/// 小于这个字节数的图不值得重编码（省 CPU，也避免二次压缩损伤）。
const int kChatImageMinBytes = 300 * 1024;

const String _logTag = 'ImagePrep';

/// 预处理结果：新字节 + 扩展名（重编码后统一 `jpg`，GIF/未处理沿用原扩展名）。
class PreparedImage {
  const PreparedImage({required this.bytes, required this.extension});

  final Uint8List bytes;

  /// 不带点的扩展名（`jpg` / `png` / `gif` ...）。
  final String extension;
}

/// PNG 里的透明通道靠重编码为 JPEG 会变黑，所以带 alpha 的 PNG 保持 PNG。
PreparedImage prepareChatImage(
  Uint8List bytes, {
  required String fileName,
  int maxEdge = kChatImageMaxEdge,
  int quality = kChatImageQuality,
}) {
  final ext = _extensionOf(fileName);
  if (ext == 'gif' || bytes.length < kChatImageMinBytes) {
    return PreparedImage(bytes: bytes, extension: ext.isEmpty ? 'png' : ext);
  }
  try {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) {
      return PreparedImage(bytes: bytes, extension: ext.isEmpty ? 'png' : ext);
    }
    final longEdge = decoded.width > decoded.height
        ? decoded.width
        : decoded.height;
    var out = decoded;
    if (longEdge > maxEdge) {
      final scale = maxEdge / longEdge;
      out = img.copyResize(
        decoded,
        width: (decoded.width * scale).round(),
        height: (decoded.height * scale).round(),
        interpolation: img.Interpolation.average,
      );
    }
    // 重编码本身就会丢掉原文件的 EXIF；带 alpha 的图仍出 PNG。
    final hasAlpha = decoded.numChannels == 4;
    final encoded = hasAlpha
        ? Uint8List.fromList(img.encodePng(out, level: 6))
        : Uint8List.fromList(img.encodeJpg(out, quality: quality));
    if (encoded.length >= bytes.length) {
      return PreparedImage(bytes: bytes, extension: ext.isEmpty ? 'png' : ext);
    }
    return PreparedImage(bytes: encoded, extension: hasAlpha ? 'png' : 'jpg');
  } catch (e) {
    log.warn('图片预处理失败，按原图发送: $e', tag: _logTag);
    return PreparedImage(bytes: bytes, extension: ext.isEmpty ? 'png' : ext);
  }
}

String _extensionOf(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0 || dot == name.length - 1) return '';
  return name.substring(dot + 1).toLowerCase();
}
