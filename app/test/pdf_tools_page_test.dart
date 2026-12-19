import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:universal_converter/src/pages/pdf_tools_page.dart';

void main() {
  testWidgets('PDF 工具箱提供 A3 转 A4 模式并说明拆分规则', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: PdfToolsPage())),
    );

    await tester.tap(find.text('A3 转 A4'));
    await tester.pump();

    expect(find.textContaining('按实际版面自动寻找中缝'), findsOneWidget);
  });

  testWidgets('PDF 工具箱提供图片转 PDF 模式与页面尺寸选项', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: PdfToolsPage())),
    );

    await tester.tap(find.text('图片转 PDF'));
    await tester.pump();

    expect(find.text('选择图片文件（可多选）'), findsOneWidget);
    expect(find.text('原始尺寸'), findsOneWidget);
    expect(find.textContaining('每张图片一页'), findsOneWidget);
  });
}
