import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:converter_core/converter_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

void main() {
  group('PPTX 生成', () {
    test('Markdown 按标题分页并生成完整的 OOXML 包', () async {
      const source = '''
# 项目概览

这是第一段介绍。

## 关键功能

- 本地转换
- 离线 OCR

### 使用说明

先选择文件，再选择输出格式。
''';
      final result = await Converter.convert(
        input: Uint8List.fromList(utf8.encode(source)),
        source: FileFormat.md,
        target: FileFormat.pptx,
        sourceFileName: '概览.md',
      );

      final archive = ZipDecoder().decodeBytes(result.bytes);
      final names = archive.files
          .where((file) => file.isFile)
          .map((f) => f.name)
          .toSet();
      expect(names, contains('[Content_Types].xml'));
      expect(names, contains('ppt/presentation.xml'));
      expect(names, contains('ppt/slideMasters/slideMaster1.xml'));
      expect(names, contains('ppt/slideLayouts/slideLayout1.xml'));
      expect(names, contains('ppt/theme/theme1.xml'));
      expect(names, contains('ppt/slides/slide1.xml'));
      expect(names, contains('ppt/slides/slide2.xml'));

      final contentTypes = _text(archive, '[Content_Types].xml');
      expect(contentTypes, contains('presentationml.presentation.main+xml'));
      expect(contentTypes, contains('/ppt/slides/slide2.xml'));

      final presentation = _text(archive, 'ppt/presentation.xml');
      expect(presentation, contains('cx="12192000" cy="6858000"'));
      expect(presentation, contains('<p:sldId id="256"'));
      expect(presentation, contains('<p:sldId id="257"'));

      final first = _text(archive, 'ppt/slides/slide1.xml');
      expect(first, contains('项目概览'));
      expect(first, contains('这是第一段介绍。'));
      final second = _text(archive, 'ppt/slides/slide2.xml');
      expect(second, contains('关键功能'));
      expect(second, contains('本地转换'));
      expect(second, contains('离线 OCR'));

      // 所有 XML 部件都必须是良构的。
      for (final name in names.where((name) => name.endsWith('.xml'))) {
        final bytes = archive.files.firstWhere((f) => f.name == name).content;
        expect(
          () => XmlDocument.parse(utf8.decode(bytes as List<int>)),
          returnsNormally,
          reason: name,
        );
      }
    });

    test('长文本自动分页，不会只生成一页', () async {
      final source = List.generate(
        60,
        (index) => '第 ${index + 1} 段：这是一段用于验证自动分页的中文内容。',
      ).join('\n\n');
      final result = await Converter.convert(
        input: Uint8List.fromList(utf8.encode(source)),
        source: FileFormat.txt,
        target: FileFormat.pptx,
        sourceFileName: '长文.txt',
      );
      final archive = ZipDecoder().decodeBytes(result.bytes);
      final slides = archive.files
          .where(
            (file) => file.isFile && file.name.startsWith('ppt/slides/slide'),
          )
          .toList();
      expect(slides.length, greaterThan(1));
      final first = _text(archive, 'ppt/slides/slide1.xml');
      expect(first, contains('长文'));
    });

    test('CSV 生成表格幻灯片并保留表头', () async {
      final rows = List.generate(
        12,
        (index) => '姓名${index + 1},城市${index + 1},备注${index + 1}',
      ).join('\n');
      final source = '姓名,城市,备注\n$rows\n';
      final result = await Converter.convert(
        input: Uint8List.fromList(utf8.encode(source)),
        source: FileFormat.csv,
        target: FileFormat.pptx,
        sourceFileName: '名单.csv',
      );
      final archive = ZipDecoder().decodeBytes(result.bytes);
      final xml = _slideContaining(archive, '姓名');
      expect(xml, contains('<a:tbl>'));
      expect(xml, contains('姓名1'));
      expect(xml, contains('城市1'));
      expect(xml, contains('E8F0FE'));
      expect(xml, contains('<a:tr h="360000">'));

      final tableSlides = archive.files
          .where(
            (file) =>
                file.isFile &&
                file.name.startsWith('ppt/slides/slide') &&
                utf8.decode(file.content as List<int>).contains('<a:tbl>'),
          )
          .map((file) => utf8.decode(file.content as List<int>))
          .toList();
      expect(tableSlides.length, greaterThan(1));
      for (final slide in tableSlides) {
        expect(slide, contains('姓名'));
        expect(slide, isNot(contains('（续）（续）')));
      }
    });

    test('生成结果可被现有 PPTX 读取器回读', () async {
      const source = '''
# 回读标题

正文第一段。

## 第二节

- 条目甲
- 条目乙
''';
      final pptx = await Converter.convert(
        input: Uint8List.fromList(utf8.encode(source)),
        source: FileFormat.md,
        target: FileFormat.pptx,
        sourceFileName: '回读.md',
      );
      final text = await Converter.convert(
        input: pptx.bytes,
        source: FileFormat.pptx,
        target: FileFormat.txt,
        sourceFileName: '回读.pptx',
      );
      final decoded = utf8.decode(text.bytes);
      expect(decoded, contains('回读标题'));
      expect(decoded, contains('正文第一段'));
      expect(decoded, contains('第二节'));
      expect(decoded, contains('条目甲'));
      expect(decoded, contains('条目乙'));
    });

    test('关系目标全部存在，且返回 PPTX 排版提示', () async {
      final result = await Converter.convert(
        input: Uint8List.fromList(utf8.encode('# 标题\n\n正文')),
        source: FileFormat.md,
        target: FileFormat.pptx,
        sourceFileName: '关系.md',
      );
      final archive = ZipDecoder().decodeBytes(result.bytes);
      final names = archive.files
          .where((file) => file.isFile)
          .map((file) => file.name)
          .toSet();

      for (final name in names.where((name) => name.endsWith('.rels'))) {
        final document = XmlDocument.parse(_text(archive, name));
        final base = _relationshipBase(name);
        for (final relationship in document.findAllElements('Relationship')) {
          final target = relationship.getAttribute('Target');
          if (target == null || target.startsWith('http')) continue;
          final resolved = _resolve(base, target);
          expect(names, contains(resolved), reason: '$name -> $target');
        }
      }

      expect(result.warnings.any((w) => w.contains('PPTX')), isTrue);
      expect(supportedTargetsOf[FileFormat.md], contains(FileFormat.pptx));
      // v1.7 起 PDF 可按文字位置近似重建并生成基础 PPTX。
      expect(supportedTargetsOf[FileFormat.pdf], contains(FileFormat.pptx));
    });
  });
}

String _text(Archive archive, String name) {
  final file = archive.files.firstWhere((entry) => entry.name == name);
  return utf8.decode(file.content as List<int>);
}

String _slideContaining(Archive archive, String needle) {
  for (final file in archive.files) {
    if (!file.isFile || !file.name.startsWith('ppt/slides/slide')) continue;
    final text = utf8.decode(file.content as List<int>);
    if (text.contains(needle)) return text;
  }
  fail('没有找到包含 $needle 的幻灯片');
}

String _relationshipBase(String relsName) {
  if (relsName == '_rels/.rels') return '';
  final marker = '/_rels/';
  final index = relsName.lastIndexOf(marker);
  if (index < 0) return '';
  return relsName.substring(0, index + 1);
}

String _resolve(String base, String target) {
  final segments = <String>[];
  for (final segment in '$base$target'.split('/')) {
    if (segment.isEmpty || segment == '.') continue;
    if (segment == '..') {
      if (segments.isNotEmpty) segments.removeLast();
      continue;
    }
    segments.add(segment);
  }
  return segments.join('/');
}
