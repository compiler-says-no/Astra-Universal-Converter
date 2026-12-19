import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:converter_core/converter_core.dart';
import 'package:converter_core/src/docx/docx_reader.dart';
import 'package:converter_core/src/epub/epub_reader.dart';
import 'package:converter_core/src/pdf/pdf_text_extractor.dart';
import 'package:converter_core/src/pdf/pdf_writer.dart';
import 'package:converter_core/src/pptx/pptx_reader.dart';
import 'package:converter_core/src/xlsx/xlsx_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

/// 全量功能矩阵验收：覆盖 4.x 声明的每一种支持组合与主要错误路径。
///
/// 运行：flutter test test/functional_matrix_test.dart --concurrency=1
void main() {
  final font = File('assets/fonts/LXGWWenKaiLite-Regular.ttf').readAsBytesSync();
  final boldFont =
      File('assets/fonts/LXGWWenKaiLite-Medium.ttf').readAsBytesSync();

  const needle = '功能验收';
  const csvNeedle = '张三';

  final markdown = '''
# 万能转换器功能验收

这是本地转换内核的功能验收样例，包含**加粗**、*斜体*与`代码`。

## 列表

- 第一项功能验收
- 第二项

## 表格

| 指标 | 一月 | 二月 |
| --- | --- | --- |
| 收入 | 128 | 156 |
| 成本 | 56 | 62 |

## 代码

```dart
void main() => print('功能验收');
```
''';

  final txtBytes = Uint8List.fromList(utf8.encode(
    '万能转换器功能验收\n\n第一段：文件不出设备。\n第二段：全部本地完成。\n',
  ));
  final mdBytes = Uint8List.fromList(utf8.encode(markdown));
  final htmlBytes = Uint8List.fromList(utf8.encode('''
<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="utf-8"><title>功能验收</title></head>
<body>
  <h1>万能转换器功能验收</h1>
  <p>这是<strong>本地</strong>转换的<em>验收</em>页面。</p>
  <table><tr><th>姓名</th><th>部门</th></tr><tr><td>张三</td><td>研发</td></tr></table>
  <ul><li>第一项</li><li>第二项</li></ul>
</body></html>
'''));
  final csvBytes = Uint8List.fromList(utf8.encode(
    '姓名,部门,城市\n张三,研发,北京\n李四,产品,上海\n王五,设计,深圳\n',
  ));

  late final Uint8List docxBytes;
  late final Uint8List xlsxBytes;
  late final Uint8List pptxBytes;
  late final Uint8List pdfBytes;
  late final Uint8List epubBytes;

  setUpAll(() async {
    docxBytes = (await Converter.convert(
      input: mdBytes,
      source: FileFormat.md,
      target: FileFormat.docx,
      sourceFileName: '功能验收.md',
    ))
        .bytes;
    xlsxBytes = (await Converter.convert(
      input: csvBytes,
      source: FileFormat.csv,
      target: FileFormat.xlsx,
      sourceFileName: '名单.csv',
    ))
        .bytes;
    pptxBytes = (await Converter.convert(
      input: mdBytes,
      source: FileFormat.md,
      target: FileFormat.pptx,
      sourceFileName: '功能验收.md',
    ))
        .bytes;
    pdfBytes = (await Converter.convert(
      input: mdBytes,
      source: FileFormat.md,
      target: FileFormat.pdf,
      sourceFileName: '功能验收.md',
      pdfFontBytes: font,
      pdfBoldFontBytes: boldFont,
    ))
        .bytes;
    epubBytes = (await Converter.convert(
      input: mdBytes,
      source: FileFormat.md,
      target: FileFormat.epub,
      sourceFileName: '功能验收.md',
    ))
        .bytes;
  });

  final sources = <FileFormat, Uint8List Function()>{};
  sources[FileFormat.txt] = () => txtBytes;
  sources[FileFormat.md] = () => mdBytes;
  sources[FileFormat.html] = () => htmlBytes;
  sources[FileFormat.csv] = () => csvBytes;
  sources[FileFormat.docx] = () => docxBytes;
  sources[FileFormat.xlsx] = () => xlsxBytes;
  sources[FileFormat.pptx] = () => pptxBytes;
  sources[FileFormat.pdf] = () => pdfBytes;
  sources[FileFormat.epub] = () => epubBytes;

  String sourceNeedle(FileFormat source) =>
      (source == FileFormat.csv || source == FileFormat.xlsx)
          ? csvNeedle
          : needle;

  group('文档格式全矩阵', () {
    for (final source in sources.keys) {
      final expectedTargets = supportedTargetsOf[source]!;
      test('${source.label} 的 ${expectedTargets.length} 个目标格式全部成功', () async {
        for (final target in expectedTargets) {
          final result = await Converter.convert(
            input: sources[source]!(),
            source: source,
            target: target,
            sourceFileName: '矩阵.${source.extension}',
            pdfFontBytes: target == FileFormat.pdf ? font : null,
            pdfBoldFontBytes: target == FileFormat.pdf ? boldFont : null,
          );

          expect(result.bytes, isNotEmpty,
              reason: '${source.extension} → ${target.extension} 输出为空');
          expect(result.suggestedFileName.endsWith('.${target.extension}'), isTrue,
              reason: '${source.extension} → ${target.extension} 文件名错误');

          _expectSignature(result.bytes, target,
              context: '${source.extension} → ${target.extension}');

          if (target == FileFormat.txt ||
              target == FileFormat.md ||
              target == FileFormat.html ||
              target == FileFormat.csv) {
            final text = utf8.decode(result.bytes, allowMalformed: true);
            expect(text, contains(sourceNeedle(source)),
                reason: '${source.extension} → ${target.extension} 丢失正文');
            if (target == FileFormat.html) {
              expect(text.toLowerCase(), contains('<html'));
              expect(text.toLowerCase(), isNot(contains('<script>')));
            }
          } else if (target == FileFormat.docx) {
            final text = _docText(DocxReader.read(result.bytes));
            expect(text, contains(sourceNeedle(source)),
                reason: '${source.extension} → docx 丢失正文');
          } else if (target == FileFormat.xlsx) {
            final workbook = XlsxReader.read(result.bytes);
            final text = workbook.sheets
                .expand((sheet) => sheet.rows.expand((row) => row))
                .join(' ');
            expect(text, contains(csvNeedle),
                reason: '${source.extension} → xlsx 丢失表格内容');
          } else if (target == FileFormat.pptx) {
            final text = _docText(PptxReader.read(result.bytes));
            expect(text, contains(sourceNeedle(source)),
                reason: '${source.extension} → pptx 丢失正文');
          } else if (target == FileFormat.epub) {
            final text = _docText(EpubReader.read(result.bytes));
            expect(text, contains(sourceNeedle(source)),
                reason: '${source.extension} → epub 丢失正文');
          } else if (target == FileFormat.pdf) {
            expect(PdfTools.pageCount(result.bytes), greaterThan(0));
            final extracted = PdfTextExtractor.extract(result.bytes);
            expect(extracted.replaceAll(RegExp(r'\s+'), ''),
                contains(sourceNeedle(source)),
                reason: '${source.extension} → pdf 丢失可提取正文');
          }
        }
      }, timeout: const Timeout(Duration(minutes: 5)));
    }
  });

  group('不支持组合与错误输入', () {
    test('源与目标相同直接拒绝', () async {
      await expectLater(
        Converter.convert(
          input: txtBytes,
          source: FileFormat.txt,
          target: FileFormat.txt,
          sourceFileName: 'a.txt',
        ),
        throwsA(isA<ConversionException>()),
      );
    });

    test('未声明组合给出明确错误', () async {
      final cases = <(FileFormat, FileFormat, Uint8List)>[
        (FileFormat.pdf, FileFormat.xlsx, pdfBytes),
        (FileFormat.docx, FileFormat.xlsx, docxBytes),
        (FileFormat.xlsx, FileFormat.docx, xlsxBytes),
        (FileFormat.pptx, FileFormat.docx, pptxBytes),
        (FileFormat.png, FileFormat.pptx, _samplePng()),
      ];
      for (final (source, target, input) in cases) {
        await expectLater(
          Converter.convert(
            input: input,
            source: source,
            target: target,
            sourceFileName: 'x.${source.extension}',
          ),
          throwsA(isA<ConversionException>()),
          reason: '${source.extension} → ${target.extension} 应被拒绝',
        );
      }
    });

    test('损坏的 docx / pdf / epub / 图片不会崩溃', () async {
      final corruptZip = Uint8List.fromList([0x50, 0x4B, 0x03, 0x04, 1, 2, 3]);
      await expectLater(
        Converter.convert(
          input: corruptZip,
          source: FileFormat.docx,
          target: FileFormat.txt,
          sourceFileName: 'broken.docx',
        ),
        throwsA(isA<ConversionException>()),
      );

      final corruptPdf =
          Uint8List.fromList(utf8.encode('%PDF-1.4\n1 0 obj << >> endobj\n'));
      await expectLater(
        Converter.convert(
          input: corruptPdf,
          source: FileFormat.pdf,
          target: FileFormat.txt,
          sourceFileName: 'broken.pdf',
        ),
        throwsA(anyOf(isA<ConversionException>(), isA<PdfToolException>())),
      );

      await expectLater(
        Converter.convert(
          input: corruptZip,
          source: FileFormat.epub,
          target: FileFormat.txt,
          sourceFileName: 'broken.epub',
        ),
        throwsA(isA<ConversionException>()),
      );

      await expectLater(
        Converter.convert(
          input: Uint8List.fromList([1, 2, 3, 4, 5]),
          source: FileFormat.png,
          target: FileFormat.jpg,
          sourceFileName: 'broken.png',
        ),
        throwsA(isA<ConversionException>()),
      );
    });

    test('扫描件 PDF 无文本时提示改用 OCR', () async {
      final blank = await _blankPdf();
      await expectLater(
        Converter.convert(
          input: blank,
          source: FileFormat.pdf,
          target: FileFormat.txt,
          sourceFileName: '扫描件.pdf',
        ),
        throwsA(
          isA<ConversionException>().having(
            (error) => error.message,
            'message',
            contains('OCR'),
          ),
        ),
      );
    });

    test('非法字幕内容给出错误', () async {
      await expectLater(
        Converter.convert(
          input: Uint8List.fromList(utf8.encode('这不是字幕')),
          source: FileFormat.srt,
          target: FileFormat.vtt,
          sourceFileName: 'bad.srt',
        ),
        throwsA(isA<ConversionException>()),
      );
    });

    test('EPUB 内容加密被拒绝且不解密', () async {
      final drm = _epubWithRights();
      await expectLater(
        Converter.convert(
          input: drm,
          source: FileFormat.epub,
          target: FileFormat.txt,
          sourceFileName: 'drm.epub',
        ),
        throwsA(isA<ConversionException>()),
      );
    });

    test('HTML 脚本不执行也不写入输出', () async {
      final source = Uint8List.fromList(utf8.encode('''
<html><body><h1>安全验收</h1>
<script>alert('xss')</script>
<p onclick="alert(1)">正文</p></body></html>
'''));
      final result = await Converter.convert(
        input: source,
        source: FileFormat.html,
        target: FileFormat.md,
        sourceFileName: 'script.html',
      );
      final output = utf8.decode(result.bytes).toLowerCase();
      expect(output, isNot(contains('<script')));
      expect(output, isNot(contains('alert(')));
      expect(result.warnings.any((w) => w.contains('脚本')), isTrue);
    });
  });

  group('字幕互转', () {
    final srt = Uint8List.fromList(utf8.encode(
      '1\n00:00:01,000 --> 00:00:03,500\n第一句台词\n\n'
      '2\n00:00:04,000 --> 00:00:06,000\n第二句台词\n换行台词\n',
    ));

    test('SRT → VTT → ASS → SRT 时间轴与台词保留', () async {
      final vtt = await Converter.convert(
        input: srt,
        source: FileFormat.srt,
        target: FileFormat.vtt,
        sourceFileName: 'a.srt',
      );
      expect(utf8.decode(vtt.bytes), allOf(contains('WEBVTT'), contains('第一句台词')));

      final ass = await Converter.convert(
        input: vtt.bytes,
        source: FileFormat.vtt,
        target: FileFormat.ass,
        sourceFileName: 'a.vtt',
      );
      expect(utf8.decode(ass.bytes), allOf(contains('[Script Info]'), contains('第二句台词')));

      final back = await Converter.convert(
        input: ass.bytes,
        source: FileFormat.ass,
        target: FileFormat.srt,
        sourceFileName: 'a.ass',
      );
      final text = utf8.decode(back.bytes);
      expect(text, allOf(contains('第一句台词'), contains('第二句台词'), contains('00:00:04,000')));
    });

    test('字幕转纯文本只保留台词', () async {
      final result = await Converter.convert(
        input: srt,
        source: FileFormat.srt,
        target: FileFormat.txt,
        sourceFileName: 'a.srt',
      );
      final text = utf8.decode(result.bytes);
      expect(text, contains('第一句台词'));
      expect(text, isNot(contains('-->')));
    });
  });

  group('文本编码', () {
    const text = '万能转换器：本地离线转换。';

    test('五种编码往返一致', () {
      for (final encoding in TextEncodingConverter.encodings) {
        final encoded = TextEncodingConverter.encode(text, encoding);
        final decoded = TextEncodingConverter.decode(encoded);
        expect(decoded, text, reason: encoding);
        expect(TextEncodingConverter.detect(encoded), encoding, reason: encoding);
      }
    });

    test('GBK 无法表示的字符明确报错', () {
      expect(
        () => TextEncodingConverter.encode('表情😀无法编码', 'GBK'),
        throwsA(isA<FormatException>()),
      );
    });

    test('未内置的编码明确报错', () {
      expect(
        () => TextEncodingConverter.encode(text, 'Big5'),
        throwsA(isA<FormatException>()),
      );
    });

    test('编码互转可用于 txt 转换写入', () {
      final gbk = TextEncodingConverter.encode(text, 'GBK');
      final converted = TextEncodingConverter.convert(gbk, target: 'UTF-16 LE');
      expect(TextEncodingConverter.decode(converted), text);
    });
  });

  group('图片全矩阵', () {
    test('PNG → JPEG/WebP/GIF 像素尺寸一致且可解码', () async {
      final png = _samplePng(width: 320, height: 200);
      for (final target in [
        FileFormat.jpg,
        FileFormat.webp,
        FileFormat.gif,
        FileFormat.png,
      ]) {
        if (target == FileFormat.png) continue;
        final result = await Converter.convert(
          input: png,
          source: FileFormat.png,
          target: target,
          sourceFileName: '图.png',
        );
        final decoded = img.decodeImage(result.bytes);
        expect(decoded, isNotNull, reason: '${target.extension} 无法解码');
        expect(decoded!.width, 320, reason: target.extension);
        expect(decoded.height, 200, reason: target.extension);
      }
    });

    test('缩放上限生效', () async {
      final png = _samplePng(width: 800, height: 400);
      final result = await Converter.convert(
        input: png,
        source: FileFormat.png,
        target: FileFormat.jpg,
        sourceFileName: '大图.png',
        options: const ConversionOptions(imageMaxDimension: 200),
      );
      final decoded = img.decodeImage(result.bytes)!;
      expect(decoded.width, 200);
      expect(decoded.height, 100);
    });

    test('JPEG 质量参数影响体积', () async {
      final png = _samplePng(width: 400, height: 300);
      final low = await Converter.convert(
        input: png,
        source: FileFormat.png,
        target: FileFormat.jpg,
        sourceFileName: 'q.png',
        options: const ConversionOptions(imageQuality: 20),
      );
      final high = await Converter.convert(
        input: png,
        source: FileFormat.png,
        target: FileFormat.jpg,
        sourceFileName: 'q.png',
        options: const ConversionOptions(imageQuality: 95),
      );
      expect(low.bytes.length, lessThan(high.bytes.length));
    });

    test('JPEG/WebP/GIF 均可回到 PNG', () async {
      final png = _samplePng(width: 160, height: 120);
      for (final source in [FileFormat.jpg, FileFormat.webp, FileFormat.gif]) {
        final encoded = await Converter.convert(
          input: png,
          source: FileFormat.png,
          target: source,
          sourceFileName: 'src.png',
        );
        final result = await Converter.convert(
          input: encoded.bytes,
          source: source,
          target: FileFormat.png,
          sourceFileName: 'src.${source.extension}',
        );
        expect(_expectSignature(result.bytes, FileFormat.png), isTrue);
        expect(img.decodeImage(result.bytes), isNotNull);
      }
    });

    test('PNG / JPEG 均可转为单页 PDF', () async {
      for (final (source, bytes) in [
        (FileFormat.png, _samplePng(width: 320, height: 200)),
        (
          FileFormat.jpg,
          img.encodeJpg(
            img.decodeImage(_samplePng(width: 240, height: 360))!,
          ),
        ),
      ]) {
        final result = await Converter.convert(
          input: bytes,
          source: source,
          target: FileFormat.pdf,
          sourceFileName: '图.${source.extension}',
        );
        _expectSignature(result.bytes, FileFormat.pdf,
            context: '${source.extension} → pdf');
        expect(PdfTools.pageCount(result.bytes), 1);
        expect(result.suggestedFileName, '图.pdf');
      }
    });

    test('GIF 转 PDF 时提示只保留第一帧', () async {
      final result = await Converter.convert(
        input: _animatedGif(),
        source: FileFormat.gif,
        target: FileFormat.pdf,
        sourceFileName: 'anim.gif',
      );
      _expectSignature(result.bytes, FileFormat.pdf);
      expect(PdfTools.pageCount(result.bytes), 1);
      expect(result.warnings.any((w) => w.contains('第一帧')), isTrue);
    });

    test('GIF 动图只保留第一帧并给出提示', () async {
      final gif = _animatedGif();
      final result = await Converter.convert(
        input: gif,
        source: FileFormat.gif,
        target: FileFormat.png,
        sourceFileName: 'anim.gif',
      );
      expect(img.decodeImage(result.bytes), isNotNull);
      expect(result.warnings.any((w) => w.contains('第一帧')), isTrue);
    });
  });

  group('PDF 工具箱', () {
    test('页数统计、逐页拆分、范围拆分、合并、旋转', () async {
      final pdf = await _multiPagePdf(font, boldFont, pages: 3);
      expect(PdfTools.pageCount(pdf), 3);

      final each = PdfTools.splitEveryPage(pdf);
      expect(each.length, 3);
      expect(each.every((one) => PdfTools.pageCount(one) == 1), isTrue);

      final ranges = PdfTools.split(pdf, const [
        PdfPageRange(1, 1),
        PdfPageRange(2, 3),
      ]);
      expect(ranges.map(PdfTools.pageCount).toList(), [1, 2]);

      final merged = PdfTools.merge([pdf, pdf]);
      expect(PdfTools.pageCount(merged), 6);
      expect(PdfTextExtractor.extract(merged), contains('功能验收'));

      final rotated = PdfTools.rotate(pdf, pages: {2}, degrees: 180);
      expect(PdfTools.pageCount(rotated), 3);
      expect(utf8.decode(rotated, allowMalformed: true), contains('/Rotate'));
    });

    test('非法范围 / 角度 / 空输入给出明确错误', () async {
      final pdf = await _multiPagePdf(font, boldFont, pages: 2);
      expect(() => PdfTools.split(pdf, const [PdfPageRange(0, 1)]),
          throwsA(isA<PdfToolException>()));
      expect(() => PdfTools.split(pdf, const [PdfPageRange(2, 1)]),
          throwsA(isA<PdfToolException>()));
      expect(() => PdfTools.split(pdf, const [PdfPageRange(1, 3)]),
          throwsA(isA<PdfToolException>()));
      expect(() => PdfTools.rotate(pdf, degrees: 45),
          throwsA(isA<PdfToolException>()));
      expect(() => PdfTools.rotate(pdf, pages: {5}),
          throwsA(isA<PdfToolException>()));
      expect(() => PdfTools.merge(const []),
          throwsA(isA<PdfToolException>()));
    });
  });

  group('格式识别', () {
    test('扩展名缺失时按文件头识别', () {
      expect(
        FileFormat.detect('noext', Uint8List.fromList(utf8.encode('%PDF-1.7\n'))),
        FileFormat.pdf,
      );
      expect(FileFormat.detect('noext', _samplePng()), FileFormat.png);
      expect(
        FileFormat.detect('noext', Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0])),
        FileFormat.jpg,
      );
      expect(
        FileFormat.detect('noext', Uint8List.fromList(utf8.encode('GIF89a....'))),
        FileFormat.gif,
      );
      expect(FileFormat.detect('page.html', txtBytes), FileFormat.html);
      expect(FileFormat.detect('x', docxBytes), FileFormat.docx);
      expect(FileFormat.detect('x', xlsxBytes), FileFormat.xlsx);
      expect(FileFormat.detect('x', pptxBytes), FileFormat.pptx);
      expect(FileFormat.detect('x', epubBytes), FileFormat.epub);
    });

    test('扩展名别名映射正确', () {
      for (final name in ['a.markdown', 'a.MD']) {
        expect(FileFormat.fromExtension(name), FileFormat.md);
      }
      expect(FileFormat.fromExtension('a.htm'), FileFormat.html);
      expect(FileFormat.fromExtension('a.jpeg'), FileFormat.jpg);
      expect(FileFormat.fromExtension('a.heif'), FileFormat.heic);
      expect(FileFormat.fromExtension('a.unknown'), isNull);
    });
  });

  group('进度回调', () {
    test('文档与图片转换都会报告进度并以 1 结束', () async {
      final events = <(String, double)>[];
      await Converter.convert(
        input: mdBytes,
        source: FileFormat.md,
        target: FileFormat.pdf,
        sourceFileName: '进度.md',
        pdfFontBytes: font,
        pdfBoldFontBytes: boldFont,
        onProgress: (stage, fraction) => events.add((stage, fraction)),
      );
      expect(events, isNotEmpty);
      expect(events.last.$2, 1);
      expect(events.every((event) => event.$2 >= 0 && event.$2 <= 1), isTrue);

      final imageEvents = <double>[];
      await Converter.convert(
        input: _samplePng(),
        source: FileFormat.png,
        target: FileFormat.jpg,
        sourceFileName: '进度.png',
        onProgress: (_, fraction) => imageEvents.add(fraction),
      );
      expect(imageEvents.last, 1);
    });
  });
}

bool _expectSignature(Uint8List bytes, FileFormat format,
    {String? context}) {
  final label = context ?? format.extension;
  switch (format) {
    case FileFormat.pdf:
      expect(utf8.decode(bytes.sublist(0, 5), allowMalformed: true), '%PDF-',
          reason: '$label 不是 PDF');
    case FileFormat.docx:
    case FileFormat.xlsx:
    case FileFormat.pptx:
    case FileFormat.epub:
      expect(bytes.length > 4 && bytes[0] == 0x50 && bytes[1] == 0x4B, isTrue,
          reason: '$label 不是 ZIP/OOXML');
    case FileFormat.png:
      expect(bytes.length > 8 && bytes[0] == 0x89 && bytes[1] == 0x50, isTrue,
          reason: '$label 不是 PNG');
    case FileFormat.jpg:
      expect(bytes.length > 3 && bytes[0] == 0xFF && bytes[1] == 0xD8, isTrue,
          reason: '$label 不是 JPEG');
    case FileFormat.gif:
      expect(utf8.decode(bytes.sublist(0, 4)), startsWith('GIF8'),
          reason: '$label 不是 GIF');
    case FileFormat.webp:
      expect(utf8.decode(bytes.sublist(0, 4)), 'RIFF',
          reason: '$label 不是 WebP');
    default:
      break;
  }
  return true;
}

String _docText(DocModel model) {
  final buffer = StringBuffer(model.title);
  for (final block in model.blocks) {
    if (block is HeadingBlock) {
      for (final run in block.runs) {
        buffer.write(run.text);
      }
    } else if (block is ParagraphBlock) {
      for (final run in block.runs) {
        buffer.write(run.text);
      }
    } else if (block is ListBlock) {
      for (final item in block.items) {
        for (final run in item) {
          buffer.write(run.text);
        }
      }
    } else if (block is TableBlock) {
      for (final row in block.rows) {
        buffer.write(row.join(' '));
      }
    } else if (block is CodeBlock) {
      buffer.write(block.text);
    } else if (block is FootnoteBlock) {
      for (final run in block.runs) {
        buffer.write(run.text);
      }
    }
  }
  return buffer.toString();
}

Uint8List _samplePng({int width = 240, int height = 160}) {
  final image = img.Image(width: width, height: height, numChannels: 4);
  for (final pixel in image) {
    pixel
      ..r = (pixel.x * 255 ~/ width)
      ..g = (pixel.y * 255 ~/ height)
      ..b = 128
      ..a = 200;
  }
  return img.encodePng(image);
}

/// 两帧 GIF，用于验证只保留第一帧。
Uint8List _animatedGif() {
  final first = img.Image(width: 40, height: 40);
  img.fill(first, color: img.ColorRgb8(255, 0, 0));
  final second = img.Image(width: 40, height: 40);
  img.fill(second, color: img.ColorRgb8(0, 0, 255));
  return img.encodeGif(img.Image.from(first)..addFrame(second));
}

Future<Uint8List> _blankPdf() async {
  final document = pw.Document();
  document.addPage(
    pw.Page(
      pageFormat: PdfPageFormat.a4,
      build: (context) => pw.Container(
        decoration: const pw.BoxDecoration(color: PdfColors.grey300),
      ),
    ),
  );
  return document.save();
}

Future<Uint8List> _multiPagePdf(
  Uint8List font,
  Uint8List boldFont, {
  required int pages,
}) async {
  final blocks = <DocBlock>[];
  for (var index = 1; index <= pages; index++) {
    blocks.add(HeadingBlock(1, [InlineRun('功能验收 第 $index 页')]));
    blocks.add(ParagraphBlock([InlineRun('这是第 $index 页的正文内容。' * 20)]));
    if (index < pages) blocks.add(const PageBreakBlock());
  }
  return PdfWriter.writeDoc(
    DocModel(title: '功能验收', blocks: blocks),
    fontBytes: font,
    boldFontBytes: boldFont,
  );
}

Uint8List _epubWithRights() {
  final archive = Archive();
  void add(String name, List<int> bytes) {
    archive.addFile(ArchiveFile.bytes(name, bytes));
  }

  add('mimetype', utf8.encode('application/epub+zip'));
  add('META-INF/container.xml', utf8.encode('''
<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
'''));
  add('OEBPS/content.opf', utf8.encode('''
<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="id">drm</dc:identifier>
    <dc:title>DRM</dc:title><dc:language>zh</dc:language>
  </metadata>
  <manifest><item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/></manifest>
  <spine><itemref idref="c1"/></spine>
</package>
'''));
  add('OEBPS/text/ch1.xhtml', utf8.encode(
    '<html xmlns="http://www.w3.org/1999/xhtml"><body><p>正文</p></body></html>',
  ));
  add('META-INF/rights.xml', utf8.encode('<rights/>'));
  return Uint8List.fromList(ZipEncoder().encode(archive));
}
