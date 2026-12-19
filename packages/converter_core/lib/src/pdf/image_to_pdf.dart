import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'pdf_writer.dart';

/// 把一张或多张图片按「一图一页」合成 PDF。
///
/// PNG / JPEG 直接嵌入，避免二次编码损失；GIF、WebP 等先解码为首帧再
/// 转成 PNG。图片不会上传，也不会被写入临时文件。
class ImageToPdf {
  static Future<Uint8List> convert(
    List<Uint8List> images, {
    PdfPageSize pageSize = PdfPageSize.a4,
    bool fitToPage = true,
    double margin = 24,
  }) async {
    if (images.isEmpty) {
      throw const FormatException('没有可转换为 PDF 的图片。');
    }

    final document = pw.Document(
      title: '图片转 PDF',
      author: 'Astra Universal Converter',
      creator: 'Astra Universal Converter',
    );

    for (final bytes in images) {
      final image = pw.MemoryImage(_embedBytes(bytes));
      final width = image.width?.toDouble();
      final height = image.height?.toDouble();
      if (width == null || height == null || width <= 0 || height <= 0) {
        throw const FormatException('无法读取图片尺寸，请确认文件未损坏。');
      }

      if (fitToPage) {
        document.addPage(
          pw.Page(
            pageFormat: pageSize == PdfPageSize.letter
                ? PdfPageFormat.letter
                : PdfPageFormat.a4,
            margin: pw.EdgeInsets.all(margin),
            build: (context) => pw.Image(image, fit: pw.BoxFit.contain),
          ),
        );
      } else {
        // 按 96 DPI 把像素换算成点（1 英寸 = 72 点），页面与图片等大。
        final format = PdfPageFormat(width * 72 / 96, height * 72 / 96);
        document.addPage(
          pw.Page(
            pageFormat: format,
            margin: pw.EdgeInsets.zero,
            build: (context) => pw.Image(image, fit: pw.BoxFit.fill),
          ),
        );
      }
    }

    return document.save();
  }

  /// PDF 引擎原生支持 PNG / JPEG；其余格式先解码再转成无损 PNG。
  static Uint8List _embedBytes(Uint8List bytes) {
    if (_isPng(bytes) || _isJpeg(bytes)) return bytes;
    final decoded = img.decodeImage(bytes);
    if (decoded == null) {
      throw const FormatException('无法解码图片，请确认文件未损坏。');
    }
    return img.encodePng(decoded);
  }

  static bool _isPng(Uint8List bytes) =>
      bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47;

  static bool _isJpeg(Uint8List bytes) =>
      bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF;
}
