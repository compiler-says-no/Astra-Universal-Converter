import 'dart:convert';
import 'dart:typed_data';

import 'package:converter_core/converter_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// 图片转 PDF 验收。
void main() {
  test('多张图片按顺序合成，一图一页', () async {
    final pdf = await ImageToPdf.convert([
      _png(120, 80, 255),
      _png(80, 120, 120),
      _png(100, 100, 0),
    ]);

    expect(utf8.decode(pdf.sublist(0, 5)), '%PDF-');
    expect(PdfTools.pageCount(pdf), 3);
  });

  test('A4 适配模式使用标准 A4 页面', () async {
    final pdf = await ImageToPdf.convert([_png(320, 200, 180)]);
    final raw = latin1.decode(pdf, allowInvalid: true);
    final box =
        RegExp(r'/MediaBox\s*\[\s*0\s+0\s+([0-9.]+)\s+([0-9.]+)\]')
            .firstMatch(raw)!;
    expect(double.parse(box.group(1)!), closeTo(595.28, 0.1));
    expect(double.parse(box.group(2)!), closeTo(841.89, 0.1));
  });

  test('原始尺寸模式按 96 DPI 换算页面大小', () async {
    final pdf = await ImageToPdf.convert(
      [_png(960, 480, 200)],
      fitToPage: false,
    );
    final raw = latin1.decode(pdf, allowInvalid: true);
    final box =
        RegExp(r'/MediaBox\s*\[\s*0\s+0\s+([0-9.]+)\s+([0-9.]+)\]')
            .firstMatch(raw)!;
    expect(double.parse(box.group(1)!), closeTo(720, 0.01));
    expect(double.parse(box.group(2)!), closeTo(360, 0.01));
  });

  test('空列表与损坏图片给出明确错误', () async {
    expect(
      () => ImageToPdf.convert(const []),
      throwsA(isA<FormatException>()),
    );
    await expectLater(
      ImageToPdf.convert([Uint8List.fromList([1, 2, 3])]),
      throwsA(isA<FormatException>()),
    );
  });
}

Uint8List _png(int width, int height, int alpha) {
  final image = img.Image(width: width, height: height, numChannels: 4);
  for (final pixel in image) {
    pixel
      ..r = (pixel.x * 255 ~/ width)
      ..g = (pixel.y * 255 ~/ height)
      ..b = 128
      ..a = alpha;
  }
  return img.encodePng(image);
}
