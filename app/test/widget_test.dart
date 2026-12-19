import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:universal_converter/src/pages/media_page.dart';
import 'package:universal_converter/src/theme.dart';

void main() {
  testWidgets('音视频 / OCR 页面可以渲染并切换标签', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: const Scaffold(body: MediaPage()),
      ),
    );

    expect(find.text('音视频 / OCR'), findsOneWidget);
    expect(find.text('音视频转换'), findsOneWidget);

    await tester.tap(find.text('OCR 文字识别'));
    await tester.pumpAndSettle();

    expect(find.text('选择图片或扫描版 PDF'), findsOneWidget);
    expect(find.text('开始识别'), findsOneWidget);
  });
}
