import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:converter_core/converter_core.dart';
import 'package:converter_core/src/pdf/pdf_text_extractor.dart';
import 'package:converter_core/src/pdf/pdf_writer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// 压力测试：大文件、大批量、连续转换、内存与耗时。
///
/// 运行：flutter test test/stress_test.dart --concurrency=1
/// 指标以 [STRESS] 前缀打印，供测试报告引用。
void main() {
  final font = File('assets/fonts/LXGWWenKaiLite-Regular.ttf').readAsBytesSync();
  final boldFont =
      File('assets/fonts/LXGWWenKaiLite-Medium.ttf').readAsBytesSync();

  group('压力测试', () {
    test('大文本 1 MB：txt → docx / html / pdf', () async {
      final builder = StringBuffer();
      var index = 0;
      while (builder.length < 1000000) {
        builder.write('第 ${++index} 段：万能转换器压力测试文本，'
            '用于验证大文件解析、排版与内存占用。');
        if (index % 3 == 0) {
          builder.write('\n\n');
        } else {
          builder.write('\n');
        }
      }
      final input = Uint8List.fromList(utf8.encode(builder.toString()));

      for (final target in [
        FileFormat.docx,
        FileFormat.html,
        FileFormat.pdf,
      ]) {
        final before = ProcessInfo.currentRss;
        final watch = Stopwatch()..start();
        final result = await Converter.convert(
          input: input,
          source: FileFormat.txt,
          target: target,
          sourceFileName: '大文本.txt',
          pdfFontBytes: target == FileFormat.pdf ? font : null,
          pdfBoldFontBytes: target == FileFormat.pdf ? boldFont : null,
        );
        watch.stop();
        final peak = ProcessInfo.currentRss;
        _metric(
          '大文本 1MB → ${target.extension}',
          inputBytes: input.length,
          outputBytes: result.bytes.length,
          elapsed: watch.elapsed,
          rssBefore: before,
          rssAfter: peak,
          extra: target == FileFormat.pdf
              ? '${PdfTools.pageCount(result.bytes)} 页'
              : null,
        );
        expect(result.bytes, isNotEmpty);
        if (target == FileFormat.pdf) {
          expect(PdfTools.pageCount(result.bytes), greaterThan(10));
          expect(PdfTextExtractor.extract(result.bytes), contains('压力测试'));
        }
      }
    }, timeout: const Timeout(Duration(minutes: 10)));

    test('大表格 10000 行 × 8 列：csv → xlsx / csv / pdf', () async {
      final csv = StringBuffer('编号,姓名,部门,城市,指标A,指标B,指标C,备注\n');
      for (var row = 1; row <= 10000; row++) {
        csv.write('$row,用户$row,部门${row % 20},城市${row % 30},'
            '${row * 1.5},${row * 2.5},${row * 3.5},压力测试行$row\n');
      }
      final input = Uint8List.fromList(utf8.encode(csv.toString()));

      late Uint8List xlsxBytes;
      for (final target in [
        FileFormat.xlsx,
        FileFormat.html,
        FileFormat.pdf,
      ]) {
        final before = ProcessInfo.currentRss;
        final watch = Stopwatch()..start();
        final result = await Converter.convert(
          input: input,
          source: FileFormat.csv,
          target: target,
          sourceFileName: '大表格.csv',
          pdfFontBytes: target == FileFormat.pdf ? font : null,
          pdfBoldFontBytes: target == FileFormat.pdf ? boldFont : null,
        );
        watch.stop();
        _metric(
          '大表格 10000×8 → ${target.extension}',
          inputBytes: input.length,
          outputBytes: result.bytes.length,
          elapsed: watch.elapsed,
          rssBefore: before,
          rssAfter: ProcessInfo.currentRss,
        );
        expect(result.bytes, isNotEmpty);
        if (target == FileFormat.xlsx) xlsxBytes = result.bytes;
      }

      final before = ProcessInfo.currentRss;
      final watch = Stopwatch()..start();
      final csvBack = await Converter.convert(
        input: xlsxBytes,
        source: FileFormat.xlsx,
        target: FileFormat.csv,
        sourceFileName: '大表格.xlsx',
      );
      watch.stop();
      _metric(
        '大表格 10000×8 → xlsx→csv 回读',
        inputBytes: xlsxBytes.length,
        outputBytes: csvBack.bytes.length,
        elapsed: watch.elapsed,
        rssBefore: before,
        rssAfter: ProcessInfo.currentRss,
      );
      expect(utf8.decode(csvBack.bytes), contains('压力测试行10000'));
    }, timeout: const Timeout(Duration(minutes: 10)));

    test('批量 100 个 Markdown → DOCX', () async {
      final source = Uint8List.fromList(utf8.encode(
        '# 批量压力测试\n\n## 小节\n\n- 项目一\n- 项目二\n\n| 列A | 列B |\n| --- | --- |\n| 1 | 2 |\n',
      ));
      final before = ProcessInfo.currentRss;
      final watch = Stopwatch()..start();
      var failures = 0;
      var totalBytes = 0;
      for (var index = 1; index <= 100; index++) {
        try {
          final result = await Converter.convert(
            input: source,
            source: FileFormat.md,
            target: FileFormat.docx,
            sourceFileName: '批量$index.md',
          );
          totalBytes += result.bytes.length;
          expect(result.suggestedFileName, '批量$index.docx');
        } catch (_) {
          failures++;
        }
      }
      watch.stop();
      _metric(
        '批量 100 × md→docx',
        inputBytes: source.length * 100,
        outputBytes: totalBytes,
        elapsed: watch.elapsed,
        rssBefore: before,
        rssAfter: ProcessInfo.currentRss,
        extra: '失败 $failures 个，单文件平均 ${(watch.elapsedMilliseconds / 100).toStringAsFixed(1)} ms',
      );
      expect(failures, 0);
      expect(totalBytes, greaterThan(0));
    }, timeout: const Timeout(Duration(minutes: 10)));

    test('连续 300 次混合转换的内存稳定性', () async {
      final png = _samplePng(width: 1280, height: 720);
      final txt = Uint8List.fromList(utf8.encode('连续转换压力测试正文。\n' * 50));
      final before = ProcessInfo.currentRss;
      final watch = Stopwatch()..start();
      var failures = 0;
      for (var index = 0; index < 300; index++) {
        try {
          if (index.isEven) {
            await Converter.convert(
              input: txt,
              source: FileFormat.txt,
              target: index % 4 == 0 ? FileFormat.md : FileFormat.html,
              sourceFileName: '连续.txt',
            );
          } else {
            await Converter.convert(
              input: png,
              source: FileFormat.png,
              target: index % 4 == 1 ? FileFormat.jpg : FileFormat.webp,
              sourceFileName: '连续.png',
            );
          }
        } catch (_) {
          failures++;
        }
      }
      watch.stop();
      final after = ProcessInfo.currentRss;
      _metric(
        '连续 300 次混合转换',
        inputBytes: txt.length * 150 + png.length * 150,
        outputBytes: 0,
        elapsed: watch.elapsed,
        rssBefore: before,
        rssAfter: after,
        extra: '失败 $failures 个，RSS 增长 ${_mb(after - before)}',
      );
      expect(failures, 0);
      // 允许一定的分配抖动，但连续转换不应出现数量级增长。
      expect(after - before, lessThan(512 * 1024 * 1024));
    }, timeout: const Timeout(Duration(minutes: 10)));

    test('PDF 大批量合并、拆分与旋转', () async {
      final page = await _multiPagePdf(font, boldFont, pages: 2);
      const copies = 40;
      final before = ProcessInfo.currentRss;
      final mergeWatch = Stopwatch()..start();
      final merged = PdfTools.merge(List.filled(copies, page));
      mergeWatch.stop();
      expect(PdfTools.pageCount(merged), copies * 2);
      _metric(
        '合并 $copies 份 × 2 页 PDF',
        inputBytes: page.length * copies,
        outputBytes: merged.length,
        elapsed: mergeWatch.elapsed,
        rssBefore: before,
        rssAfter: ProcessInfo.currentRss,
      );

      final splitWatch = Stopwatch()..start();
      final pages = PdfTools.splitEveryPage(merged);
      splitWatch.stop();
      expect(pages.length, copies * 2);
      _metric(
        '拆分 ${pages.length} 页 PDF',
        inputBytes: merged.length,
        outputBytes: pages.fold(0, (sum, one) => sum + one.length),
        elapsed: splitWatch.elapsed,
        rssBefore: before,
        rssAfter: ProcessInfo.currentRss,
      );

      final rotateWatch = Stopwatch()..start();
      final rotated = PdfTools.rotate(merged, degrees: 90);
      rotateWatch.stop();
      expect(PdfTools.pageCount(rotated), copies * 2);
      _metric(
        '旋转 ${copies * 2} 页 PDF',
        inputBytes: merged.length,
        outputBytes: rotated.length,
        elapsed: rotateWatch.elapsed,
        rssBefore: before,
        rssAfter: ProcessInfo.currentRss,
      );
    }, timeout: const Timeout(Duration(minutes: 10)));

    test('大图片 3000×2000：PNG → JPEG / WebP（含缩放）', () async {
      final png = _samplePng(width: 3000, height: 2000);
      for (final target in [FileFormat.jpg, FileFormat.webp]) {
        final before = ProcessInfo.currentRss;
        final watch = Stopwatch()..start();
        final result = await Converter.convert(
          input: png,
          source: FileFormat.png,
          target: target,
          sourceFileName: '大图.png',
          options: const ConversionOptions(
            imageQuality: 85,
            imageMaxDimension: 1920,
          ),
        );
        watch.stop();
        _metric(
          '大图片 3000×2000 → ${target.extension}（长边 1920）',
          inputBytes: png.length,
          outputBytes: result.bytes.length,
          elapsed: watch.elapsed,
          rssBefore: before,
          rssAfter: ProcessInfo.currentRss,
        );
        final decoded = img.decodeImage(result.bytes)!;
        expect(decoded.width, 1920);
        expect(decoded.height, 1280);
      }
    }, timeout: const Timeout(Duration(minutes: 10)));

    test('批量字幕 500 条 SRT → VTT', () async {
      final srt = StringBuffer();
      for (var index = 1; index <= 500; index++) {
        final start = _clock(index * 2);
        final end = _clock(index * 2 + 1);
        srt.write('$index\n$start --> $end\n第 $index 条压力测试字幕\n\n');
      }
      final input = Uint8List.fromList(utf8.encode(srt.toString()));
      final before = ProcessInfo.currentRss;
      final watch = Stopwatch()..start();
      final result = await Converter.convert(
        input: input,
        source: FileFormat.srt,
        target: FileFormat.vtt,
        sourceFileName: '大字幕.srt',
      );
      watch.stop();
      _metric(
        '500 条字幕 srt→vtt',
        inputBytes: input.length,
        outputBytes: result.bytes.length,
        elapsed: watch.elapsed,
        rssBefore: before,
        rssAfter: ProcessInfo.currentRss,
      );
      final text = utf8.decode(result.bytes);
      expect(text, contains('第 500 条压力测试字幕'));
      expect(RegExp('-->').allMatches(text).length, 500);
    }, timeout: const Timeout(Duration(minutes: 5)));
  });
}

void _metric(
  String name, {
  required int inputBytes,
  required int outputBytes,
  required Duration elapsed,
  required int rssBefore,
  required int rssAfter,
  String? extra,
}) {
  final buffer = StringBuffer('[STRESS] $name | 输入 ${_mb(inputBytes)} | '
      '输出 ${_mb(outputBytes)} | 耗时 ${elapsed.inMilliseconds} ms | '
      'RSS ${_mb(rssBefore)} → ${_mb(rssAfter)}');
  if (extra != null) buffer.write(' | $extra');
  // ignore: avoid_print
  print(buffer.toString());
}

String _mb(int bytes) => '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';

String _clock(int seconds) {
  final duration = Duration(seconds: seconds);
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(duration.inHours)}:${two(duration.inMinutes % 60)}:'
      '${two(duration.inSeconds % 60)},000';
}

Uint8List _samplePng({required int width, required int height}) {
  final image = img.Image(width: width, height: height, numChannels: 3);
  for (final pixel in image) {
    pixel
      ..r = (pixel.x * 255 ~/ width)
      ..g = (pixel.y * 255 ~/ height)
      ..b = (pixel.x + pixel.y) % 256;
  }
  return img.encodePng(image);
}

Future<Uint8List> _multiPagePdf(
  Uint8List font,
  Uint8List boldFont, {
  required int pages,
}) async {
  final blocks = <DocBlock>[];
  for (var index = 1; index <= pages; index++) {
    blocks.add(HeadingBlock(1, [InlineRun('压力测试 第 $index 页')]));
    blocks.add(ParagraphBlock([InlineRun('这是第 $index 页的正文内容。' * 20)]));
    if (index < pages) blocks.add(const PageBreakBlock());
  }
  return PdfWriter.writeDoc(
    DocModel(title: '压力测试', blocks: blocks),
    fontBytes: font,
    boldFontBytes: boldFont,
  );
}
