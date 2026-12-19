import 'dart:io';

import 'package:converter_core/converter_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:universal_converter/src/controller/converter_controller.dart';

/// 应用层队列与取消行为验收。
///
/// 运行：flutter test test/converter_controller_test.dart --concurrency=1
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('ucv_controller_test');
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  File writeFile(String name, String content) =>
      File('${temp.path}/$name')..writeAsStringSync(content);

  test('批量队列去重、目标交集与全部完成', () async {
    final txt = writeFile('甲.txt', '第一部分\n\n第二部分\n');
    final md = writeFile('乙.md', '# 标题\n\n正文段落。\n');
    final txt2 = writeFile('丙.txt', '另一份文本。\n');

    final controller = ConverterController();
    await controller.acceptPaths([txt.path, md.path, txt2.path, txt.path]);

    expect(controller.items.length, 3, reason: '重复路径应被去重');
    expect(controller.isBatch, isTrue);
    expect(controller.availableTargets, contains(FileFormat.html));
    expect(controller.availableTargets, isNot(contains(FileFormat.xlsx)));

    controller.chooseTarget(FileFormat.html);
    expect(controller.items.every((item) => item.target == FileFormat.html),
        isTrue);

    await controller.convert();

    expect(controller.busy, isFalse);
    expect(controller.completedCount, 3);
    expect(controller.items.every((item) => item.status == ConversionStatus.done),
        isTrue);
    expect(controller.items.every((item) => item.result != null), isTrue);
    expect(controller.overallProgress, 1.0);
    expect(
      controller.items.every((item) =>
          item.result!.suggestedFileName.endsWith('.html')),
      isTrue,
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('目标格式无交集时退回首个文件的格式，并标记不支持的文件', () async {
    final txt = writeFile('文本.txt', '内容\n');
    final png = File('${temp.path}/图片.png')
      ..writeAsBytesSync(_tinyPng());

    final controller = ConverterController();
    await controller.acceptPaths([txt.path, png.path]);

    controller.chooseTarget(FileFormat.docx);
    await controller.convert();

    final textItem = controller.items.firstWhere((item) => item.name == '文本.txt');
    final imageItem = controller.items.firstWhere((item) => item.name == '图片.png');
    expect(textItem.status, ConversionStatus.done);
    expect(imageItem.status, ConversionStatus.failed);
    expect(imageItem.error, contains('不支持'));
    expect(imageItem.target, isNull);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('转换过程中取消后不再继续后续文件', () async {
    final big = StringBuffer();
    for (var index = 0; index < 6000; index++) {
      big.write('第 $index 段：取消压力测试文本，用于延长转换时间。\n\n');
    }
    final first = writeFile('大文件1.txt', big.toString());
    final second = writeFile('大文件2.txt', big.toString());

    final controller = ConverterController();
    await controller.acceptPaths([first.path, second.path]);
    controller.chooseTarget(FileFormat.pdf);

    final done = controller.convert();
    await Future<void>.delayed(const Duration(milliseconds: 120));
    controller.cancel();
    await done;

    expect(controller.busy, isFalse);
    final statuses = controller.items.map((item) => item.status).toList();
    expect(statuses.first, ConversionStatus.canceled);
    expect(statuses, everyElement(ConversionStatus.canceled));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('更换目标格式会清空上一次结果', () async {
    final file = writeFile('重置.txt', '重置测试\n');
    final controller = ConverterController();
    await controller.acceptPaths([file.path]);
    controller.chooseTarget(FileFormat.html);

    await controller.convert();
    expect(controller.items.first.result, isNotNull);

    controller.chooseTarget(FileFormat.docx);
    expect(controller.items.first.result, isNull);
    expect(controller.items.first.status, ConversionStatus.pending);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('超过 300 MB 的文件在读取前被拒绝', () async {
    final huge = File('${temp.path}/超大.txt');
    final handle = huge.openSync(mode: FileMode.write);
    handle.truncateSync(301 * 1024 * 1024);
    handle.closeSync();

    final controller = ConverterController();
    await controller.acceptPaths([huge.path]);

    expect(controller.items, isEmpty);
    expect(controller.error, isNotNull);
    expect(controller.error, contains('300'));
  }, timeout: const Timeout(Duration(minutes: 1)));

  test('超过 80 MB 的文件给出内存提示', () async {
    final large = File('${temp.path}/大文件.txt');
    final handle = large.openSync(mode: FileMode.write);
    handle.truncateSync(81 * 1024 * 1024);
    handle.closeSync();

    final controller = ConverterController();
    await controller.acceptPaths([large.path]);

    expect(controller.items.length, 1);
    expect(controller.items.first.warning, contains('内存'));
  }, timeout: const Timeout(Duration(minutes: 2)));
}

List<int> _tinyPng() => const [
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
      0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
      0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
      0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
      0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
      0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
      0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
      0x42, 0x60, 0x82,
    ];
