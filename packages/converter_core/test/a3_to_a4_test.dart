import 'dart:convert';
import 'dart:typed_data';

import 'package:converter_core/converter_core.dart';
import 'package:converter_core/src/pdf/pdf_text_extractor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

/// A3 试卷转 A4 验收。
///
/// 运行：flutter test test/a3_to_a4_test.dart --concurrency=1
void main() {
  const a4Box = '/MediaBox [0 0 595.2756 841.8898]';
  int a4Pages(String raw) => RegExp(RegExp.escape(a4Box)).allMatches(raw).length;

  test('A3 横向试卷拆成左右两页标准 A4', () async {
    final source = await _pdf(PdfPageFormat.a3.landscape, 'LEFT-PAGE', 'RIGHT-PAGE');
    final output = PdfTools.a3ToA4(source);

    expect(PdfTools.pageCount(output), 2);
    final raw = latin1.decode(output, allowInvalid: true);
    expect(a4Pages(raw), 2);
    // 两个半页都带坐标变换，右半页平移约一个 A4 宽度。
    expect(raw, contains(' cm'));
    expect(RegExp(r'-595\.27[0-9]*').hasMatch(raw), isTrue);

    final text = PdfTextExtractor.extract(output);
    expect(text, allOf(contains('LEFT-PAGE'), contains('RIGHT-PAGE')));
  });

  test('A3 纵向页面等比缩放为一页 A4', () async {
    final source = await _pdf(PdfPageFormat.a3, 'PORTRAIT-A3', null);
    final output = PdfTools.a3ToA4(source);

    expect(PdfTools.pageCount(output), 1);
    final raw = latin1.decode(output, allowInvalid: true);
    expect(a4Pages(raw), 1);
    expect(raw, contains(' cm'));
    expect(PdfTextExtractor.extract(output), contains('PORTRAIT-A3'));
  });

  test('两页 A3 横向试卷输出四页 A4', () async {
    final document = pw.Document();
    for (var index = 1; index <= 2; index++) {
      document.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a3.landscape,
          build: (context) => pw.Text('EXAM-$index'),
        ),
      );
    }
    final output = PdfTools.a3ToA4(await document.save());

    expect(PdfTools.pageCount(output), 4);
    final raw = latin1.decode(output, allowInvalid: true);
    expect(a4Pages(raw), 4);
    expect(PdfTextExtractor.extract(output), allOf(contains('EXAM-1'), contains('EXAM-2')));
  });

  test('A4 输入保持一页且仍为标准 A4', () async {
    final source = await _pdf(PdfPageFormat.a4, 'ALREADY-A4', null);
    final output = PdfTools.a3ToA4(source);

    expect(PdfTools.pageCount(output), 1);
    expect(a4Pages(latin1.decode(output, allowInvalid: true)), 1);
    expect(PdfTextExtractor.extract(output), contains('ALREADY-A4'));
  });

  test('非标准宽页自动选择更清晰的横向 A4，并采用给定中缝与上下边界', () async {
    final document = pw.Document();
    document.addPage(
      pw.Page(
        pageFormat: const PdfPageFormat(1502.36, 694.488),
        build: (context) => pw.Stack(
          children: [
            pw.Positioned(left: 100, top: 300, child: pw.Text('LEFT-COLUMN')),
            pw.Positioned(left: 820, top: 300, child: pw.Text('RIGHT-COLUMN')),
          ],
        ),
      ),
    );
    final output = PdfTools.a3ToA4(
      await document.save(),
      guides: const {
        0: PdfA4Guide(805, top: 680, bottom: 14),
      },
    );

    expect(PdfTools.pageCount(output), 2);
    final raw = latin1.decode(output, allowInvalid: true);
    const landscapeBox = '/MediaBox [0 0 841.8898 595.2756]';
    expect(RegExp(RegExp.escape(landscapeBox)).allMatches(raw).length, 2);
    expect(PdfTextExtractor.extract(output),
        allOf(contains('LEFT-COLUMN'), contains('RIGHT-COLUMN')));
  });

  test('中缝贴近边缘时回退几何中线，不裁掉半页', () async {
    final document = pw.Document();
    document.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a3.landscape,
        build: (context) => pw.Text('GUARD-CONTENT'),
      ),
    );
    final output = PdfTools.a3ToA4(
      await document.save(),
      guides: const {0: PdfA4Guide(40)},
    );

    expect(PdfTools.pageCount(output), 2);
    final text = PdfTextExtractor.extract(output);
    expect(text, contains('GUARD-CONTENT'));
  });

  test('含行内字典的内容流文本提取不会死循环', () {
    final source = Uint8List.fromList(latin1.encode('''
%PDF-1.4
1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj
3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >> endobj
4 0 obj << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> endobj
5 0 obj << /Length 76 >> stream
BT /F1 12 Tf /P << /MCID 0 >> BDC 10 10 Td (Hello-Dict) Tj EMC ET
endstream endobj
'''));
    expect(PdfTextExtractor.extract(source), contains('Hello-Dict'));
  });

  test('损坏 PDF 明确报错', () {
    expect(
      () => PdfTools.a3ToA4(Uint8List.fromList(utf8.encode('%PDF-1.4 broken'))),
      throwsA(isA<PdfToolException>()),
    );
  });
}

Future<Uint8List> _pdf(PdfPageFormat format, String left, String? right) async {
  final document = pw.Document();
  document.addPage(
    pw.Page(
      pageFormat: format,
      build: (context) => pw.Stack(
        children: [
          pw.Positioned(left: 40, top: 40, child: pw.Text(left)),
          if (right != null)
            pw.Positioned(right: 40, top: 40, child: pw.Text(right)),
        ],
      ),
    ),
  );
  return document.save();
}
