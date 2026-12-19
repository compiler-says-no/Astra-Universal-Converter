import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:converter_core/converter_core.dart';
import 'package:flutter_test/flutter_test.dart';

/// 手动执行的样例导出（默认跳过）：
/// flutter test test/sample_export_test.dart --run-skipped
void main() {
  test('导出样例文件', () async {
    final font = File('assets/fonts/LXGWWenKaiLite-Regular.ttf').readAsBytesSync();
    final boldFont =
        File('assets/fonts/LXGWWenKaiLite-Medium.ttf').readAsBytesSync();
    final outputDir = Directory('../../2026-11-19/universal-converter-v1/work/samples');
    outputDir.createSync(recursive: true);

    final markdown = '''
# 万能转换器 · 转换样例

本项目所有转换都在本机完成，文件不会离开设备。

## 格式互转

支持 **Word、Excel、PowerPoint、PDF** 与 **TXT、Markdown、HTML、CSV** 之间的常用组合。
中文排版、表格与列表都会尽量保留，下面是一段较长的中文用于检查自动换行效果：
在移动设备上，屏幕宽度有限，文本需要按照字符边界自动换行，而不是整段溢出页面；
标点符号应避免出现在行首，西文单词不应被随意截断。转换内核会根据字符宽度进行分行，
并在导出时对字体做子集化处理，避免生成的 PDF 体积过大。

## 数据示例

| 指标 | 一月 | 二月 | 三月 |
| --- | --- | --- | --- |
| 收入（万元） | 128 | 156 | 142 |
| 成本（万元） | 56 | 62 | 58 |
| 用户数 | 12000 | 13500 | 15000 |

## 注意

- PDF 只做文本提取，不还原版面
- docx → pdf 为文本重排，分页可能与原件不同
- 扫描件 PDF 需要 OCR，v1 不提供

```
flutter build macos --release
```
''';

    final mdBytes = Uint8List.fromList(utf8.encode(markdown));

    final pdf = await Converter.convert(
      input: mdBytes,
      source: FileFormat.md,
      target: FileFormat.pdf,
      sourceFileName: '万能转换器样例.md',
      pdfFontBytes: font,
      pdfBoldFontBytes: boldFont,
    );
    File('${outputDir.path}/sample.pdf').writeAsBytesSync(pdf.bytes);

    final docx = await Converter.convert(
      input: mdBytes,
      source: FileFormat.md,
      target: FileFormat.docx,
      sourceFileName: '万能转换器样例.md',
    );
    File('${outputDir.path}/sample.docx').writeAsBytesSync(docx.bytes);

    final html = await Converter.convert(
      input: mdBytes,
      source: FileFormat.md,
      target: FileFormat.html,
      sourceFileName: '万能转换器样例.md',
    );
    File('${outputDir.path}/sample.html').writeAsBytesSync(html.bytes);

    const csv = '姓名,部门,城市,入职时间\n张三,研发,北京,2024-03-01\n李四,产品,上海,2023-11-15\n王五,设计,深圳,2025-01-06\n';
    final xlsx = await Converter.convert(
      input: Uint8List.fromList(utf8.encode(csv)),
      source: FileFormat.csv,
      target: FileFormat.xlsx,
      sourceFileName: '员工名单.csv',
    );
    File('${outputDir.path}/员工名单.xlsx').writeAsBytesSync(xlsx.bytes);

    final csvBack = await Converter.convert(
      input: xlsx.bytes,
      source: FileFormat.xlsx,
      target: FileFormat.csv,
      sourceFileName: '员工名单.xlsx',
    );
    File('${outputDir.path}/员工名单.csv').writeAsBytesSync(csvBack.bytes);

    final xlsxPdf = await Converter.convert(
      input: xlsx.bytes,
      source: FileFormat.xlsx,
      target: FileFormat.pdf,
      sourceFileName: '员工名单.xlsx',
      pdfFontBytes: font,
      pdfBoldFontBytes: boldFont,
    );
    File('${outputDir.path}/员工名单.pdf').writeAsBytesSync(xlsxPdf.bytes);

    // 生成一个 txt → docx 的样例，供其他环节复用。
    final txtDocx = await Converter.convert(
      input: Uint8List.fromList(utf8.encode('第一行：本地转换。\n第二行：文件不出设备。\n')),
      source: FileFormat.txt,
      target: FileFormat.docx,
      sourceFileName: '说明.txt',
    );
    File('${outputDir.path}/说明.docx').writeAsBytesSync(txtDocx.bytes);

    expect(File('${outputDir.path}/sample.pdf').lengthSync(), greaterThan(1000));
    expect(File('${outputDir.path}/说明.docx').lengthSync(), greaterThan(1000));
  }, skip: '手动执行：flutter test test/sample_export_test.dart --run-skipped');
}
