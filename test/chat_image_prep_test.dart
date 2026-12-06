import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:mnchat/core/services/chat_image_prep.dart';

Uint8List _noisyPng(int w, int h, {bool alpha = false}) {
  final image = img.Image(width: w, height: h, numChannels: alpha ? 4 : 3);
  var seed = 0x2F6E2B1;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF;
      final r = seed & 0xFF;
      final g = (seed >> 8) & 0xFF;
      final b = (seed >> 16) & 0xFF;
      if (alpha) {
        image.setPixelRgba(x, y, r, g, b, (r + g) & 0xFF);
      } else {
        image.setPixelRgb(x, y, r, g, b);
      }
    }
  }
  return Uint8List.fromList(img.encodePng(image, level: 1));
}

Uint8List _largeJpeg(int w, int h) {
  final image = img.Image(width: w, height: h, numChannels: 3);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      image.setPixelRgb(x, y, (x * 7) % 256, (y * 5) % 256, (x + y) % 256);
    }
  }
  return Uint8List.fromList(img.encodeJpg(image, quality: 95));
}

void main() {
  test('大图长边缩到 1920，输出可解码且确实变小', () {
    final src = _largeJpeg(3200, 2400);
    expect(src.length, greaterThan(kChatImageMinBytes));
    final out = prepareChatImage(src, fileName: 'photo.jpg');

    final decoded = img.decodeImage(out.bytes)!;
    expect(decoded.width, 1920);
    expect(decoded.height, 1440);
    expect(out.bytes.length, lessThan(src.length));
    expect(out.extension, 'jpg');
  });

  test('小于阈值的小图原样返回（不做二次压缩）', () {
    final src = _noisyPng(64, 64);
    expect(src.length, lessThan(kChatImageMinBytes));
    final out = prepareChatImage(src, fileName: 'tiny.png');
    expect(out.bytes, equals(src));
    expect(out.extension, 'png');
  });

  test('GIF 不解码重编码（保留动图帧）', () {
    final src = _noisyPng(1000, 1000);
    final out = prepareChatImage(src, fileName: 'sticker.gif');
    expect(out.bytes, equals(src));
    expect(out.extension, 'gif');
  });

  test('带透明通道的大 PNG 重编码后仍是 PNG', () {
    final src = _noisyPng(1200, 1200, alpha: true);
    expect(src.length, greaterThan(kChatImageMinBytes));
    final out = prepareChatImage(src, fileName: 'logo.png');
    expect(out.extension, 'png');
    expect(img.decodeImage(out.bytes)!.numChannels, 4);
  });

  test('无法解码的字节退回原样，绝不抛', () {
    final junk = Uint8List.fromList(List<int>.filled(400 * 1024, 7));
    final out = prepareChatImage(junk, fileName: 'broken.jpg');
    expect(out.bytes, equals(junk));
  });

  test('长边不超限但体积大的图不做缩放，只重编码压缩', () {
    final src = _largeJpeg(1600, 1200);
    final out = prepareChatImage(src, fileName: 'wide.jpg');
    expect(img.decodeImage(out.bytes)!.width, 1600);
    expect(out.bytes.length, lessThanOrEqualTo(src.length));
  });
}
