import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:universal_converter/src/theme.dart';
import 'package:universal_converter/src/widgets/text_toolbox.dart';

Future<void> _pumpToolbox(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1200, 2000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(),
      home: const Scaffold(body: SingleChildScrollView(child: TextToolbox())),
    ),
  );
}

String _outputText(WidgetTester tester) {
  final widget = tester.widget<SelectableText>(find.byKey(const ValueKey('toolbox-output')));
  return widget.data ?? '';
}

void main() {
  testWidgets('文本工具箱：Base64 编码与解码', (tester) async {
    await _pumpToolbox(tester);

    await tester.enterText(find.byKey(const ValueKey('toolbox-input')), '你好 Astra');
    await tester.tap(find.byKey(const ValueKey('toolbox-run-编码')));
    await tester.pumpAndSettle();
    expect(_outputText(tester), '5L2g5aW9IEFzdHJh');

    await tester.enterText(find.byKey(const ValueKey('toolbox-input')), '5L2g5aW9IEFzdHJh');
    await tester.tap(find.byKey(const ValueKey('toolbox-run-解码')));
    await tester.pumpAndSettle();
    expect(_outputText(tester), '你好 Astra');
  });

  testWidgets('文本工具箱：错误输入给出提示且不崩溃', (tester) async {
    await _pumpToolbox(tester);

    await tester.enterText(find.byKey(const ValueKey('toolbox-input')), '不是base64@@');
    await tester.tap(find.byKey(const ValueKey('toolbox-run-解码')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Base64'), findsWidgets);
    expect(find.byKey(const ValueKey('toolbox-output')), findsNothing);
  });

  testWidgets('文本工具箱：乱码修复与 JWT 解析', (tester) async {
    await _pumpToolbox(tester);

    await tester.tap(find.byKey(const ValueKey('toolbox-cat-文本')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('toolbox-tool-mojibake')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('toolbox-input')), '浣犲ソ');
    await tester.tap(find.byKey(const ValueKey('toolbox-run-修复')));
    await tester.pumpAndSettle();
    expect(_outputText(tester), '你好');

    await tester.tap(find.byKey(const ValueKey('toolbox-cat-进阶')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('toolbox-tool-jwt')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('toolbox-input')),
      'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJ1c2VyXzEiLCJleHAiOjQxMjM0NTY3ODl9.sig',
    );
    await tester.tap(find.byKey(const ValueKey('toolbox-run-解析')));
    await tester.pumpAndSettle();
    expect(_outputText(tester), contains('user_1'));
  });

  testWidgets('文本工具箱：UUID 与随机密码无需输入即可生成', (tester) async {
    await _pumpToolbox(tester);

    await tester.tap(find.byKey(const ValueKey('toolbox-cat-进阶')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('toolbox-tool-uuid')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('toolbox-run-生成')));
    await tester.pumpAndSettle();
    final output = _outputText(tester);
    expect(output, contains('UUID'));
    expect(RegExp(r'[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}').hasMatch(output), isTrue);
    expect(output, contains('随机密码'));
  });
}