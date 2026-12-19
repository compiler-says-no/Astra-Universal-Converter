import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../formats.dart';

/// 纯 Dart 图片格式转换（PNG / JPEG / GIF / WebP）。
///
/// 动图只保留第一帧；JPEG 不支持透明通道，透明区域会合成到白色背景。
class ImageConverter {
  static Uint8List convert(
    Uint8List input,
    FileFormat target, {
    int quality = 88,
    int maxDimension = 0,
  }) {
    final decoded = img.decodeImage(input);
    if (decoded == null) {
      throw const FormatException('无法解码图片，请确认文件未损坏。');
    }

    var image = decoded;
    if (maxDimension > 0 && (image.width > maxDimension || image.height > maxDimension)) {
      if (image.width >= image.height) {
        image = img.copyResize(
          image,
          width: maxDimension,
          interpolation: img.Interpolation.linear,
        );
      } else {
        image = img.copyResize(
          image,
          height: maxDimension,
          interpolation: img.Interpolation.linear,
        );
      }
    }

    switch (target) {
      case FileFormat.jpg:
        return img.encodeJpg(_flatten(image), quality: quality.clamp(1, 100));
      case FileFormat.png:
        return img.encodePng(image);
      case FileFormat.gif:
        return img.encodeGif(image);
      case FileFormat.webp:
        return img.encodeWebP(
          image,
          quality: quality.clamp(1, 100),
          lossless: false,
        );
      default:
        throw FormatException('${target.label} 不是图片格式。');
    }
  }

  /// 把透明像素合成到白底，避免转 JPEG 后出现黑块。
  static img.Image _flatten(img.Image source) {
    final canvas = img.Image(width: source.width, height: source.height);
    img.fill(canvas, color: img.ColorRgb8(255, 255, 255));
    img.compositeImage(canvas, source);
    return canvas;
  }
}
