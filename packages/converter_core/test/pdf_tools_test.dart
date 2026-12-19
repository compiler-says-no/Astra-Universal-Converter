import 'dart:convert';
import 'dart:typed_data';

import 'package:converter_core/src/pdf/pdf_text_extractor.dart';
import 'package:converter_core/src/pdf/pdf_tools.dart';
import 'package:flutter_test/flutter_test.dart';

/// 手写最小 PDF：Helvetica、纯文本内容流，每页一条标签。
Uint8List buildTestPdf(List<String> labels) {
  final pageNumbers = <int>[];
  final contentNumbers = <int>[];
  var next = 4;
  for (var index = 0; index < labels.length; index++) {
    pageNumbers.add(next++);
    contentNumbers.add(next++);
  }

  final objects = <int, String>{};
  objects[1] = '<< /Type /Catalog /Pages 2 0 R >>';
  objects[2] =
      '<< /Type /Pages /Kids [${pageNumbers.map((n) => '$n 0 R').join(' ')}] '
      '/Count ${labels.length} >>';
  objects[3] = '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>';

  for (var index = 0; index < labels.length; index++) {
    final escaped = labels[index]
        .replaceAll(r'\', r'\\')
        .replaceAll('(', r'\(')
        .replaceAll(')', r'\)');
    final content = 'BT /F1 24 Tf 72 700 Td ($escaped) Tj ET';
    objects[pageNumbers[index]] =
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] '
        '/Resources << /Font << /F1 3 0 R >> >> '
        '/Contents ${contentNumbers[index]} 0 R >>';
    objects[contentNumbers[index]] =
        '<< /Length ${content.length} >>\nstream\n$content\nendstream';
  }

  final output = BytesBuilder();
  output.add(latin1.encode('%PDF-1.4\n'));
  final offsets = <int, int>{};
  final maxNumber = objects.keys.reduce((a, b) => a > b ? a : b);
  for (var number = 1; number <= maxNumber; number++) {
    final body = objects[number];
    if (body == null) continue;
    offsets[number] = output.length;
    output.add(latin1.encode('$number 0 obj\n$body\nendobj\n'));
  }
  final xrefOffset = output.length;
  output.add(latin1.encode('xref\n0 ${maxNumber + 1}\n'));
  output.add(latin1.encode('0000000000 65535 f \n'));
  for (var number = 1; number <= maxNumber; number++) {
    final offset = offsets[number] ?? 0;
    output.add(
      latin1.encode('${offset.toString().padLeft(10, '0')} 00000 n \n'),
    );
  }
  output.add(latin1.encode(
    'trailer\n<< /Size ${maxNumber + 1} /Root 1 0 R >>\n'
    'startxref\n$xrefOffset\n%%EOF\n',
  ));
  return output.takeBytes();
}

int countRotation(Uint8List pdf, int degrees) {
  final text = latin1.decode(pdf, allowInvalid: true);
  return RegExp('/Rotate\\s+$degrees(?!\\d)').allMatches(text).length;
}

void main() {
  test('pageCount 返回正确页数', () {
    final pdf = buildTestPdf(['ALPHA-ONE', 'BETA-TWO', 'GAMMA-THREE']);
    expect(PdfTools.pageCount(pdf), 3);
    expect(PdfTools.pageCount(buildTestPdf(['ONLY-ONE'])), 1);
  });

  test('合并两份文档后页数与文本顺序正确', () {
    final first = buildTestPdf(['ALPHA-ONE', 'BETA-TWO', 'GAMMA-THREE']);
    final second = buildTestPdf(['DELTA-FOUR', 'EPSILON-FIVE', 'ZETA-SIX']);

    final merged = PdfTools.merge([first, second]);
    expect(PdfTools.pageCount(merged), 6);

    final text = PdfTextExtractor.extract(merged);
    const labels = [
      'ALPHA-ONE',
      'BETA-TWO',
      'GAMMA-THREE',
      'DELTA-FOUR',
      'EPSILON-FIVE',
      'ZETA-SIX',
    ];
    var previous = -1;
    for (final label in labels) {
      final index = text.indexOf(label);
      expect(index, greaterThan(previous), reason: '$label 未按顺序出现');
      previous = index;
    }
  });

  test('每页拆分页数正确且内容对应', () {
    const labels = ['ALPHA-ONE', 'BETA-TWO', 'GAMMA-THREE'];
    final pdf = buildTestPdf(labels);

    final parts = PdfTools.splitEveryPage(pdf);
    expect(parts.length, 3);
    for (var index = 0; index < parts.length; index++) {
      expect(PdfTools.pageCount(parts[index]), 1);
      final text = PdfTextExtractor.extract(parts[index]);
      expect(text, contains(labels[index]));
      for (var other = 0; other < labels.length; other++) {
        if (other == index) continue;
        expect(text, isNot(contains(labels[other])));
      }
    }
  });

  test('按范围拆分（1-2、3）结果正确', () {
    const labels = ['ALPHA-ONE', 'BETA-TWO', 'GAMMA-THREE'];
    final pdf = buildTestPdf(labels);

    final parts = PdfTools.split(pdf, const [
      PdfPageRange(1, 2),
      PdfPageRange(3, 3),
    ]);
    expect(parts.length, 2);
    expect(PdfTools.pageCount(parts[0]), 2);
    expect(PdfTools.pageCount(parts[1]), 1);

    final firstText = PdfTextExtractor.extract(parts[0]);
    expect(firstText, contains('ALPHA-ONE'));
    expect(firstText, contains('BETA-TWO'));
    expect(firstText, isNot(contains('GAMMA-THREE')));

    final secondText = PdfTextExtractor.extract(parts[1]);
    expect(secondText, contains('GAMMA-THREE'));
    expect(secondText, isNot(contains('ALPHA-ONE')));
  });

  test('越界或倒置的页面范围抛异常', () {
    final pdf = buildTestPdf(['ALPHA-ONE', 'BETA-TWO']);
    expect(
      () => PdfTools.split(pdf, const [PdfPageRange(0, 1)]),
      throwsA(isA<PdfToolException>()),
    );
    expect(
      () => PdfTools.split(pdf, const [PdfPageRange(2, 1)]),
      throwsA(isA<PdfToolException>()),
    );
    expect(
      () => PdfTools.split(pdf, const [PdfPageRange(1, 3)]),
      throwsA(isA<PdfToolException>()),
    );
  });

  test('旋转后页面字典含正确的 /Rotate', () {
    final pdf = buildTestPdf(['ALPHA-ONE', 'BETA-TWO', 'GAMMA-THREE']);

    final rotated = PdfTools.rotate(pdf, pages: {2}, degrees: 180);
    expect(PdfTools.pageCount(rotated), 3);
    expect(countRotation(rotated, 180), 1);
    expect(countRotation(rotated, 90), 0);
    final text = PdfTextExtractor.extract(rotated);
    expect(text, contains('ALPHA-ONE'));
    expect(text, contains('BETA-TWO'));
    expect(text, contains('GAMMA-THREE'));

    final allRotated = PdfTools.rotate(pdf, degrees: 90);
    expect(countRotation(allRotated, 90), 3);

    expect(
      () => PdfTools.rotate(pdf, degrees: 45),
      throwsA(isA<PdfToolException>()),
    );
    expect(
      () => PdfTools.rotate(pdf, pages: {4}),
      throwsA(isA<PdfToolException>()),
    );
  });

  test('无效 PDF 数据抛 PdfToolException', () {
    expect(
      () => PdfTools.pageCount(Uint8List.fromList(utf8.encode('not a pdf'))),
      throwsA(isA<PdfToolException>()),
    );
    expect(
      () => PdfTools.merge(const []),
      throwsA(isA<PdfToolException>()),
    );
  });
}
