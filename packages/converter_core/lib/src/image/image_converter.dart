import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../formats.dart';

/// 图片裁剪区域，坐标使用 0–1 的归一化比例。
class ImageCrop {
  const ImageCrop({
    this.left = 0,
    this.top = 0,
    this.right = 1,
    this.bottom = 1,
  });

  final double left;
  final double top;
  final double right;
  final double bottom;

  bool get isFull =>
      left <= 0 && top <= 0 && right >= 1 && bottom >= 1;

  /// 限制在合法范围内，并保证至少保留 1% 的宽高。
  ImageCrop normalized() {
    final l = left.clamp(0.0, 0.99);
    final t = top.clamp(0.0, 0.99);
    final r = right.clamp(l + 0.01, 1.0);
    final b = bottom.clamp(t + 0.01, 1.0);
    return ImageCrop(left: l, top: t, right: r, bottom: b);
  }

  Map<String, dynamic> toJson() => {
        'left': left,
        'top': top,
        'right': right,
        'bottom': bottom,
      };

  static ImageCrop fromJson(dynamic json) {
    if (json is! Map) return const ImageCrop();
    double read(String key, double fallback) {
      final value = json[key];
      return value is num ? value.toDouble() : fallback;
    }

    return ImageCrop(
      left: read('left', 0),
      top: read('top', 0),
      right: read('right', 1),
      bottom: read('bottom', 1),
    ).normalized();
  }

  @override
  bool operator ==(Object other) =>
      other is ImageCrop &&
      other.left == left &&
      other.top == top &&
      other.right == right &&
      other.bottom == bottom;

  @override
  int get hashCode => Object.hash(left, top, right, bottom);
}

/// 纯 Dart 图片格式转换（PNG / JPEG / GIF / WebP）。
///
/// 动图只保留第一帧；JPEG 不支持透明通道，透明区域会合成到白色背景。
class ImageConverter {
  static Uint8List convert(
    Uint8List input,
    FileFormat target, {
    int quality = 88,
    int maxDimension = 0,
    bool grayscale = false,
    ImageCrop? crop,
  }) {
    img.Image? decoded;
    try {
      decoded = img.decodeImage(input);
    } catch (_) {
      // image 包对截断/损坏的图片可能直接抛 ImageException / RangeError，
      // 统一转成用户可读的格式错误，避免原始异常漏到界面。
      decoded = null;
    }
    if (decoded == null) {
      throw const FormatException('无法解码图片，请确认文件未损坏。');
    }

    var image = decoded;
    if (crop != null && !crop.isFull) {
      final normalized = crop.normalized();
      final x = (normalized.left * image.width).floor().clamp(0, image.width - 1);
      final y = (normalized.top * image.height).floor().clamp(0, image.height - 1);
      final width = ((normalized.right - normalized.left) * image.width)
          .round()
          .clamp(1, image.width - x);
      final height = ((normalized.bottom - normalized.top) * image.height)
          .round()
          .clamp(1, image.height - y);
      image = img.copyCrop(image, x: x, y: y, width: width, height: height);
    }
    if (grayscale) {
      image = img.grayscale(image);
    }
    if (maxDimension > 0 &&
        (image.width > maxDimension || image.height > maxDimension)) {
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
