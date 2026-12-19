import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:converter_core/converter_core.dart';
import 'package:converter_core/src/docx/docx_reader.dart';
import 'package:converter_core/src/docx/docx_writer.dart';
import 'package:converter_core/src/internal/zip_writer.dart';
import 'package:converter_core/src/pdf/pdf_text_extractor.dart';
import 'package:converter_core/src/pptx/pptx_reader.dart';
import 'package:converter_core/src/xlsx/xlsx_reader.dart';
import 'package:converter_core/src/xlsx/xlsx_writer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final font = File('assets/fonts/LXGWWenKaiLite-Regular.ttf')
      .readAsBytesSync();
  final boldFont = File('assets/fonts/LXGWWenKaiLite-Medium.ttf')
      .readAsBytesSync();

  test('docx 生成后可以重新解析，结构与中文内容保留', () {
    final model = DocModel(
      title: '季度报告',
      blocks: [
        HeadingBlock(1, [const InlineRun('季度报告')]),
        ParagraphBlock([
          const InlineRun('这是'),
          const InlineRun('加粗', bold: true),
          const InlineRun('与'),
          const InlineRun('斜体', italic: true),
          const InlineRun('内容。'),
        ]),
        ListBlock(
          ordered: true,
          items: [
            [const InlineRun('第一项')],
            [const InlineRun('第二项')],
          ],
        ),
        TableBlock([
          ['姓名', '部门'],
          ['张三', '研发'],
          ['李四', '产品'],
        ]),
        CodeBlock('void main() {\n  print("你好");\n}'),
      ],
    );

    final bytes = DocxWriter.write(model);
    expect(bytes.length, greaterThan(1000));

    // ZIP 容器必须包含 Word 必需部件。
    final archive = ZipDecoder().decodeBytes(bytes);
    final names = archive.files.map((f) => f.name).toSet();
    expect(names, contains('word/document.xml'));
    expect(names, contains('word/styles.xml'));
    expect(names, contains('[Content_Types].xml'));

    final parsed = DocxReader.read(bytes);
    final text = parsed.toPlainText();
    expect(text, contains('季度报告'));
    expect(text, contains('加粗'));
    expect(text, contains('第一项'));
    expect(text, contains('张三'));
  });

  test('txt → docx → html / markdown / txt 端到端转换', () async {
    final input = Uint8List.fromList(utf8.encode('第一段：你好世界。\n第二行内容。\n\n第二段。'));
    final docx = await Converter.convert(
      input: input,
      source: FileFormat.txt,
      target: FileFormat.docx,
      sourceFileName: '说明.txt',
    );
    expect(docx.suggestedFileName, '说明.docx');

    final html = await Converter.convert(
      input: docx.bytes,
      source: FileFormat.docx,
      target: FileFormat.html,
      sourceFileName: docx.suggestedFileName,
    );
    final htmlText = utf8.decode(html.bytes);
    expect(htmlText, contains('第一段'));
    expect(htmlText, contains('<meta charset="utf-8">'));

    final md = await Converter.convert(
      input: docx.bytes,
      source: FileFormat.docx,
      target: FileFormat.md,
      sourceFileName: docx.suggestedFileName,
    );
    expect(utf8.decode(md.bytes), contains('第一段'));

    final txt = await Converter.convert(
      input: docx.bytes,
      source: FileFormat.docx,
      target: FileFormat.txt,
      sourceFileName: docx.suggestedFileName,
    );
    expect(utf8.decode(txt.bytes), contains('第二行内容'));
  });

  test('CSV ↔ XLSX 双向转换保留中文、数字与前导零', () async {
    const csv = '姓名,数量,编号\n张三,120,001\n李四,3.5,002\n';
    final csvBytes = Uint8List.fromList(utf8.encode(csv));

    final xlsx = await Converter.convert(
      input: csvBytes,
      source: FileFormat.csv,
      target: FileFormat.xlsx,
      sourceFileName: '库存.csv',
    );
    final workbook = XlsxReader.read(xlsx.bytes);
    expect(workbook.sheets.first.name, '库存');
    expect(workbook.sheets.first.rows[1][0], '张三');
    expect(workbook.sheets.first.rows[1][1], '120');
    expect(workbook.sheets.first.rows[1][2], '001');

    final back = await Converter.convert(
      input: xlsx.bytes,
      source: FileFormat.xlsx,
      target: FileFormat.csv,
      sourceFileName: '库存.xlsx',
    );
    final text = utf8.decode(back.bytes);
    expect(back.bytes.sublist(0, 3), [0xEF, 0xBB, 0xBF]);
    expect(text, contains('张三,120,001'));
  });

  test('XLSX 生成器写出多工作表并可读回', () {
    final workbook = WorkbookModel([
      SheetModel('一月', [
        ['项目', '金额'],
        ['收入', '1000'],
      ]),
      SheetModel('二月', [
        ['项目', '金额'],
        ['收入', '2000'],
      ]),
    ]);
    final bytes = XlsxWriter.write(workbook);
    final parsed = XlsxReader.read(bytes);
    expect(parsed.sheets.length, 2);
    expect(parsed.sheets[1].name, '二月');
    expect(parsed.sheets[1].rows[1][1], '2000');
  });

  test('Markdown → HTML / DOCX / PDF 与 PDF 文本提取', () async {
    const markdown = '''
# 季度报告

这是**加粗**与*斜体*内容，还有 `code`。

- 第一项
- 第二项

| 指标 | 数值 |
| --- | --- |
| 收入 | 128 万 |
| 成本 | 56 万 |

```dart
void main() => print('hi');
```
''';
    final input = Uint8List.fromList(utf8.encode(markdown));

    final html = await Converter.convert(
      input: input,
      source: FileFormat.md,
      target: FileFormat.html,
      sourceFileName: '报告.md',
    );
    final htmlText = utf8.decode(html.bytes);
    expect(htmlText, contains('<h1>季度报告</h1>'));
    expect(htmlText, contains('<strong>加粗</strong>'));
    expect(htmlText, contains('<table>'));

    final docx = await Converter.convert(
      input: input,
      source: FileFormat.md,
      target: FileFormat.docx,
      sourceFileName: '报告.md',
    );
    expect(DocxReader.read(docx.bytes).toPlainText(), contains('季度报告'));

    final pdf = await Converter.convert(
      input: input,
      source: FileFormat.md,
      target: FileFormat.pdf,
      sourceFileName: '报告.md',
      pdfFontBytes: font,
      pdfBoldFontBytes: boldFont,
    );
    expect(pdf.bytes.length, greaterThan(2000));
    // 字体子集化后不应把 12MB 字体整体嵌入。
    expect(pdf.bytes.length, lessThan(2 * 1024 * 1024));

    final extracted = PdfTextExtractor.extract(pdf.bytes);
    expect(extracted, contains('季度报告'));
    expect(extracted, contains('收入'));
  });

  test('PDF → DOCX / PPTX 按版面近似重建并上报进度', () async {
    const markdown = '''
# 年度总结

第一段正文，用于验证段落重建。

## 数据

| 项目 | 数值 |
| --- | --- |
| 收入 | 128 |
''';
    final pdf = await Converter.convert(
      input: Uint8List.fromList(utf8.encode(markdown)),
      source: FileFormat.md,
      target: FileFormat.pdf,
      sourceFileName: '总结.md',
      pdfFontBytes: font,
      pdfBoldFontBytes: boldFont,
    );

    final stages = <String>[];
    final docx = await Converter.convert(
      input: pdf.bytes,
      source: FileFormat.pdf,
      target: FileFormat.docx,
      sourceFileName: '总结.pdf',
      onProgress: (stage, fraction) {
        stages.add(stage);
        expect(fraction, inInclusiveRange(0, 1));
      },
    );
    final text = DocxReader.read(docx.bytes).toPlainText();
    expect(text, contains('年度总结'));
    expect(text, contains('第一段正文'));
    expect(stages, isNotEmpty);
    expect(docx.warnings.join(), contains('近似'));

    final pptx = await Converter.convert(
      input: pdf.bytes,
      source: FileFormat.pdf,
      target: FileFormat.pptx,
      sourceFileName: '总结.pdf',
    );
    expect(PptxReader.read(pptx.bytes).toPlainText(), contains('年度总结'));
  });

  test('HTML → DOCX / TXT', () async {
    const html = '''
<html><head><meta charset="utf-8"><title>简介</title></head>
<body>
<h2>产品简介</h2>
<p>这是一个<b>本地</b>转换器，支持 <code>docx</code>。</p>
<ul><li>离线</li><li>跨平台</li></ul>
<table><tr><th>平台</th><th>状态</th></tr>
<tr><td>macOS</td><td>完成</td></tr></table>
</body></html>
''';
    final input = Uint8List.fromList(utf8.encode(html));

    final docx = await Converter.convert(
      input: input,
      source: FileFormat.html,
      target: FileFormat.docx,
      sourceFileName: '简介.html',
    );
    final text = DocxReader.read(docx.bytes).toPlainText();
    expect(text, contains('产品简介'));
    expect(text, contains('离线'));
    expect(text, contains('macOS'));

    final txt = await Converter.convert(
      input: input,
      source: FileFormat.html,
      target: FileFormat.txt,
      sourceFileName: '简介.html',
    );
    expect(utf8.decode(txt.bytes), contains('跨平台'));
  });

  test('PPTX 按页提取文字（自建最小演示文稿）', () async {
    final pptx = buildZip({
      '[Content_Types].xml': '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>',
      'ppt/presentation.xml':
          '<?xml version="1.0"?><p:presentation xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
          'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
          '<p:sldIdLst><p:sldId id="256" r:id="rId1"/></p:sldIdLst></p:presentation>',
      'ppt/_rels/presentation.xml.rels':
          '<?xml version="1.0"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
          '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" '
          'Target="slides/slide1.xml"/></Relationships>',
      'ppt/slides/slide1.xml':
          '<?xml version="1.0"?><p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
          'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">'
          '<p:cSld><p:spTree><p:sp><p:txBody><a:bodyPr/><a:p>'
          '<a:r><a:t>欢迎使用万能转换器</a:t></a:r></a:p></p:txBody></p:sp></p:spTree></p:cSld></p:sld>',
    });

    final model = PptxReader.read(pptx);
    expect(model.toPlainText(), contains('欢迎使用万能转换器'));

    final txt = await Converter.convert(
      input: pptx,
      source: FileFormat.pptx,
      target: FileFormat.txt,
      sourceFileName: '演示.pptx',
    );
    expect(utf8.decode(txt.bytes), contains('欢迎使用万能转换器'));
  });

  test('不支持的能力会明确报错', () async {
    expect(
      () => Converter.convert(
        input: Uint8List.fromList(utf8.encode('%PDF-1.4')),
        source: FileFormat.pdf,
        target: FileFormat.docx,
        sourceFileName: 'a.pdf',
      ),
      throwsA(isA<ConversionException>()),
    );
    expect(
      () => Converter.convert(
        input: Uint8List.fromList(utf8.encode('x')),
        source: FileFormat.txt,
        target: FileFormat.xlsx,
        sourceFileName: 'a.txt',
      ),
      throwsA(isA<ConversionException>()),
    );
    expect(
      () => Converter.convert(
        input: Uint8List.fromList(utf8.encode('%PDF-1.4')),
        source: FileFormat.pdf,
        target: FileFormat.pptx,
        sourceFileName: 'a.pdf',
      ),
      throwsA(isA<ConversionException>()),
    );
  });
}
