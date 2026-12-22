import 'dart:convert';
import 'dart:io';

import 'package:converter_core/converter_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:universal_converter/src/controller/converter_controller.dart';
import 'package:universal_converter/src/services/conversion_service.dart';
import 'package:universal_converter/src/ui_helpers.dart';
import 'package:universal_converter/src/widgets/quick_convert_floating_app.dart';

/// 应用层异常与边界测试：格式入口、工具函数、队列边界、浮窗渲染。
///
/// 运行：flutter test test/edge_cases_test.dart --concurrency=1
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('ucv_edge_app_test');
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  File writeFile(String name, Object content) {
    final file = File('${temp.path}/$name');
    if (content is String) {
      file.writeAsStringSync(content);
    } else if (content is List<int>) {
      file.writeAsBytesSync(content);
    }
    return file;
  }

  group('格式入口', () {
    test('targetsFor 覆盖全部格式，PDF 额外支持图片，ZIP 无目标', () {
      for (final format in FileFormat.values) {
        final targets = ConverterController.targetsFor(format);
        expect(
          targets.toSet().length,
          targets.length,
          reason: '${format.extension} 的目标格式不应重复',
        );
        expect(targets, isNot(contains(format)), reason: '不应包含源格式自身');
        for (final target in targets) {
          expect(FileFormat.values, contains(target));
        }
      }
      final pdf = ConverterController.targetsFor(FileFormat.pdf);
      expect(pdf.take(2).toList(), [FileFormat.png, FileFormat.jpg]);
      expect(pdf.skip(2), FileFormat.pdf.supportedTargets);

      expect(ConverterController.targetsFor(FileFormat.zip), isEmpty);
      expect(ConverterController.targetsFor(FileFormat.txt), isNotEmpty);
      expect(ConverterController.targetsFor(FileFormat.stl).length, 2);
      expect(ConverterController.targetsFor(FileFormat.srt).length, 4);
    });

    test('多文件目标交集为空时退回首个文件的格式列表', () async {
      final txt = writeFile('a.txt', '内容');
      final png = writeFile('b.png', _tinyPng());
      final controller = ConverterController();
      await controller.acceptPaths([txt.path, png.path]);
      final targets = controller.availableTargets;
      expect(targets, contains(FileFormat.pdf));
      expect(targets, isNot(contains(FileFormat.html)));
      expect(controller.target, targets.first);
      controller.dispose();
    });
  });

  group('格式化工具边界', () {
    test('formatBytes 的 1024 进位边界', () {
      expect(formatBytes(0), '0 B');
      expect(formatBytes(1), '1 B');
      expect(formatBytes(1023), '1023 B');
      expect(formatBytes(1024), '1.0 KB');
      expect(formatBytes(1024 * 1024 - 1), '1024.0 KB');
      expect(formatBytes(1024 * 1024), '1.0 MB');
      expect(formatBytes(5 * 1024 * 1024), '5.0 MB');
    });

    test('formatTime 对今天、今年与往年输出格式', () {
      final now = DateTime.now();
      expect(formatTime(now), startsWith('今天 '));
      final earlierThisYear = now.subtract(const Duration(days: 50));
      if (earlierThisYear.year == now.year) {
        expect(formatTime(earlierThisYear), contains('月'));
      }
      final lastYear = DateTime(now.year - 1, 3, 5, 8, 9);
      expect(formatTime(lastYear), '${now.year - 1}-03-05');
    });

    test('每个格式都有对应的视觉图标与短标签', () {
      for (final format in FileFormat.values) {
        final visual = FormatVisual.of(format);
        expect(visual.shortLabel, isNotEmpty);
        expect(visual.icon, isNotNull);
      }
    });
  });

  group('控制器异常输入边界', () {
    test('空路径列表是无操作', () async {
      final controller = ConverterController();
      await controller.acceptPaths(const []);
      expect(controller.items, isEmpty);
      expect(controller.error, isNull);
      expect(controller.availableTargets, isEmpty);
      await controller.convert();
      expect(controller.busy, isFalse);
      controller.dispose();
    });

    test('不存在的文件给出错误，不崩溃', () async {
      final controller = ConverterController();
      await controller.acceptPaths(['${temp.path}/根本不存在.txt']);
      expect(controller.items, isEmpty);
      expect(controller.error, isNotNull);
      controller.dispose();
    });

    test('无法识别的扩展名与无扩展名垃圾文件给出错误', () async {
      final unknown = writeFile('神秘.abcxyz', '未知格式内容');
      final noExt = writeFile('noext', '纯文本但没有扩展名');
      final controller = ConverterController();
      await controller.acceptPaths([unknown.path]);
      expect(controller.items, isEmpty);
      expect(controller.error, contains('无法识别'));

      await controller.acceptPaths([noExt.path]);
      expect(controller.items, isEmpty);
      expect(controller.error, contains('无法识别'));
      controller.dispose();
    });

    test('部分文件无效时保留有效文件并提示', () async {
      final valid = writeFile('有效.txt', '你好');
      final controller = ConverterController();
      await controller.acceptPaths([valid.path, '${temp.path}/不存在.txt']);
      expect(controller.items.length, 1);
      expect(controller.items.first.name, '有效.txt');
      expect(controller.notice, isNotNull);
      controller.dispose();
    });

    test('0 字节 TXT 与大写扩展名文件可正常载入', () async {
      final empty = writeFile('空文件.txt', '');
      final upper = writeFile('说明.TXT', '大写扩展名');
      final controller = ConverterController();
      await controller.acceptPaths([empty.path, upper.path]);
      expect(controller.items.length, 2);
      expect(controller.items.every((i) => i.format == FileFormat.txt), isTrue);
      expect(controller.items.first.size, 0);
      controller.dispose();
    });

    test('ZIP 文件没有可转换目标，convert 为空操作且不报错', () async {
      final zip = writeFile(
        '资料.zip',
        ZipTools.packSingle('a.txt', Uint8List.fromList('hi'.codeUnits)),
      );
      final controller = ConverterController();
      await controller.acceptPaths([zip.path]);
      expect(controller.items.length, 1);
      expect(controller.items.first.format, FileFormat.zip);
      expect(controller.availableTargets, isEmpty);
      expect(controller.target, isNull);
      await controller.convert();
      expect(controller.busy, isFalse);
      expect(controller.error, isNull);
      controller.dispose();
    });

    test('重复载入同一路径会去重', () async {
      final txt = writeFile('重复.txt', '内容');
      final controller = ConverterController();
      await controller.acceptPaths([txt.path]);
      await controller.acceptPaths([txt.path]);
      expect(controller.items.length, 1);
      controller.dispose();
    });

    test('参数设置会被限制在合理范围', () {
      final controller = ConverterController();
      controller.setImageQuality(-10);
      expect(controller.imageQuality, 1);
      controller.setImageQuality(1000);
      expect(controller.imageQuality, 100);
      controller.setImageMaxDimension(-5);
      expect(controller.imageMaxDimension, 0);
      controller.setImageMaxDimension(99999);
      expect(controller.imageMaxDimension, 16384);
      controller.setImageCrop(const ImageCrop(left: 0.8, top: 0.9, right: 0.2, bottom: 0.1));
      expect(controller.imageCrop.left <= controller.imageCrop.right, isTrue);
      expect(controller.imageCrop.top <= controller.imageCrop.bottom, isTrue);
      controller.dispose();
    });

    test('空闲时取消是安全的；没有文件时各项操作不抛异常', () async {
      final controller = ConverterController();
      expect(() => controller.cancel(), returnsNormally);
      await controller.reveal();
      controller.dispose();
    });
  });

  group('扫描件 PDF 转文档（OCR 兜底）', () {
    const native = MethodChannel('universal_converter/native');
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    setUp(() {
      messenger.setMockMethodCallHandler(pathProvider, (call) async {
        if (call.method == 'getTemporaryDirectory') return temp.path;
        return null;
      });
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(native, null);
      messenger.setMockMethodCallHandler(pathProvider, null);
    });

    test('没有文字层的 PDF 转 TXT 会走本地 OCR', () async {
      final pdf = await ImageToPdf.convert([
        Uint8List.fromList(_tinyPng()),
      ]);
      expect(PdfTextExtractor.extract(pdf).trim(), isEmpty);
      var ocrCalled = false;
      messenger.setMockMethodCallHandler(native, (call) async {
        if (call.method == 'ocr') {
          ocrCalled = true;
          final args = (call.arguments as Map).cast<String, Object?>();
          expect(File(args['path'] as String).existsSync(), isTrue);
          expect(args['language'], 'auto');
          return {'text': '识别出的文字\n第二行', 'pages': 1};
        }
        return null;
      });
      final job = await ConversionService.startConvert(
        file: PickedFile(
          name: '扫描件.pdf',
          bytes: pdf,
          format: FileFormat.pdf,
          path: '${temp.path}/扫描件.pdf',
        ),
        target: FileFormat.txt,
      );
      final result = await job.done;
      expect(ocrCalled, isTrue);
      expect(result.suggestedFileName, '扫描件.txt');
      expect(utf8.decode(result.bytes), contains('识别出的文字'));
      expect(result.warnings.any((w) => w.contains('OCR')), isTrue);
    });

    test('OCR 也识别不出文字时给出明确错误', () async {
      final pdf = await ImageToPdf.convert([
        Uint8List.fromList(_tinyPng()),
      ]);
      messenger.setMockMethodCallHandler(native, (call) async {
        if (call.method == 'ocr') return {'text': '   ', 'pages': 1};
        return null;
      });
      await expectLater(
        ConversionService.startConvert(
          file: PickedFile(
            name: '空白.pdf',
            bytes: pdf,
            format: FileFormat.pdf,
            path: '${temp.path}/空白.pdf',
          ),
          target: FileFormat.txt,
        ),
        throwsA(
          isA<ConversionException>().having(
            (e) => e.message,
            'message',
            contains('识别到文字'),
          ),
        ),
      );
    });
  });

  group('浮窗入口渲染', () {
    testWidgets('独立浮窗 App 能渲染圆形品牌圆点', (tester) async {
      await tester.pumpWidget(const QuickConvertFloatingApp());
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(FlutterLogo), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
    });
  });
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