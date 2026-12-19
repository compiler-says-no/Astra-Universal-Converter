import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:converter_core/converter_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  group('EPUB', () {
    test('TXT → EPUB → TXT/HTML 保留正文与章节', () async {
      const source = '# 第一章\n\n这是第一段中文内容。\n\n# 第二章\n\n这是第二段。';
      final epub = await Converter.convert(
        input: Uint8List.fromList(utf8.encode(source)),
        source: FileFormat.md,
        target: FileFormat.epub,
        sourceFileName: '测试书.md',
      );

      final archive = ZipDecoder().decodeBytes(epub.bytes);
      expect(archive.files.first.name, 'mimetype');
      expect(archive.files.first.compression, isNot(CompressionType.deflate));
      expect(utf8.decode(archive.files.first.content), 'application/epub+zip');
      expect(archive.files.any((file) => file.name == 'OEBPS/content.opf'), isTrue);

      final detected = FileFormat.detect('无扩展名', epub.bytes);
      expect(detected, FileFormat.epub);

      final back = await Converter.convert(
        input: epub.bytes,
        source: FileFormat.epub,
        target: FileFormat.txt,
        sourceFileName: epub.suggestedFileName,
      );
      final text = utf8.decode(back.bytes);
      expect(text, contains('这是第一段中文内容。'));
      expect(text, contains('这是第二段。'));

      final html = await Converter.convert(
        input: epub.bytes,
        source: FileFormat.epub,
        target: FileFormat.html,
        sourceFileName: epub.suggestedFileName,
      );
      expect(utf8.decode(html.bytes), contains('<h1>第一章</h1>'));
    });

    test('没有一级标题时生成单章且可读', () async {
      final epub = await Converter.convert(
        input: Uint8List.fromList(utf8.encode('普通段落一。\n\n普通段落二。')),
        source: FileFormat.txt,
        target: FileFormat.epub,
        sourceFileName: '无标题.txt',
      );
      final back = await Converter.convert(
        input: epub.bytes,
        source: FileFormat.epub,
        target: FileFormat.md,
        sourceFileName: 'book.epub',
      );
      expect(utf8.decode(back.bytes), contains('普通段落二。'));
    });
  });

  group('字幕', () {
    const srt = '1\n00:00:01,000 --> 00:00:03,500\n第一句\n\n'
        '2\n00:00:04,000 --> 00:00:06,000\n第二句\n换行\n';

    test('SRT → VTT → ASS → SRT 时间轴与台词保持一致', () async {
      final vtt = await Converter.convert(
        input: Uint8List.fromList(utf8.encode(srt)),
        source: FileFormat.srt,
        target: FileFormat.vtt,
        sourceFileName: 'a.srt',
      );
      expect(utf8.decode(vtt.bytes), startsWith('WEBVTT'));
      expect(utf8.decode(vtt.bytes), contains('00:00:01.000 --> 00:00:03.500'));

      final ass = await Converter.convert(
        input: vtt.bytes,
        source: FileFormat.vtt,
        target: FileFormat.ass,
        sourceFileName: 'a.vtt',
      );
      expect(utf8.decode(ass.bytes), contains('[Events]'));
      expect(utf8.decode(ass.bytes), contains(r'换行'));

      final back = await Converter.convert(
        input: ass.bytes,
        source: FileFormat.ass,
        target: FileFormat.srt,
        sourceFileName: 'a.ass',
      );
      final text = utf8.decode(back.bytes);
      expect(text, contains('00:00:01,000 --> 00:00:03,500'));
      expect(text, contains('第一句'));
      expect(text, contains('第二句'));
    });

    test('字幕转纯文本只保留台词', () async {
      final txt = await Converter.convert(
        input: Uint8List.fromList(utf8.encode(srt)),
        source: FileFormat.srt,
        target: FileFormat.txt,
        sourceFileName: 'a.srt',
      );
      final text = utf8.decode(txt.bytes);
      expect(text, contains('第一句'));
      expect(text, isNot(contains('00:00')));
    });
  });

  group('图片', () {
    Uint8List samplePng() {
      final image = img.Image(width: 32, height: 16);
      img.fill(image, color: img.ColorRgb8(30, 120, 220));
      return img.encodePng(image);
    }

    test('PNG → JPG/WebP/GIF 均可解码且尺寸正确', () async {
      final png = samplePng();
      for (final target in [FileFormat.jpg, FileFormat.webp, FileFormat.gif]) {
        final result = await Converter.convert(
          input: png,
          source: FileFormat.png,
          target: target,
          sourceFileName: 'a.png',
        );
        final decoded = img.decodeImage(result.bytes);
        expect(decoded, isNotNull, reason: target.label);
        expect(decoded!.width, 32);
        expect(decoded.height, 16);
      }
    });

    test('长边限制与魔数识别生效', () async {
      final png = samplePng();
      final result = await Converter.convert(
        input: png,
        source: FileFormat.png,
        target: FileFormat.jpg,
        sourceFileName: 'a.png',
        options: const ConversionOptions(imageMaxDimension: 8),
      );
      final decoded = img.decodeImage(result.bytes)!;
      expect(decoded.width, 8);
      expect(decoded.height, 4);
      expect(FileFormat.detect('noext', result.bytes), FileFormat.jpg);
    });
  });

  group('文本编码', () {
    test('UTF-8 → GBK → UTF-8 往返', () {
      const text = '中文编码测试，包含标点。';
      final gbk = TextEncodingConverter.encode(text, 'GBK');
      expect(TextEncodingConverter.detect(gbk), 'GBK');
      expect(TextEncodingConverter.decode(gbk), text);
      final back = TextEncodingConverter.convert(gbk, target: 'UTF-8');
      expect(utf8.decode(back), text);
    });

    test('UTF-16 LE/BE 与 BOM 处理', () {
      const text = 'Hello 万能转换器';
      for (final encoding in ['UTF-16 LE', 'UTF-16 BE', 'UTF-8 BOM']) {
        final bytes = TextEncodingConverter.encode(text, encoding);
        expect(TextEncodingConverter.detect(bytes), encoding);
        expect(TextEncodingConverter.decode(bytes), text);
      }
    });
  });
}
