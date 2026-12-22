import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import '../internal/xml_utils.dart';
import '../models.dart';

/// 读取 .pptx 的幻灯片顺序，按页提取标题、正文、列表与表格文字。
/// v1 不解析图片、图表、SmartArt 与动画。
class PptxReader {
  static DocModel read(Uint8List bytes) {
    const invalid = FormatException('不是有效的 PowerPoint 文档：文件已损坏或不是 PPTX 格式');
    if (bytes.length < 4 || bytes[0] != 0x50 || bytes[1] != 0x4B) {
      throw invalid;
    }
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw invalid;
    }
    final slidePaths = _slideOrder(archive);
    if (slidePaths.isEmpty) {
      throw const FormatException('不是有效的 PowerPoint 文档：未找到幻灯片内容');
    }

    final blocks = <DocBlock>[];
    for (var i = 0; i < slidePaths.length; i++) {
      final entry = _findEntry(archive, slidePaths[i]);
      if (entry == null) continue;
      final XmlDocument doc;
      try {
        doc = XmlDocument.parse(
          utf8.decode(entry.content as List<int>, allowMalformed: true),
        );
      } catch (_) {
        continue;
      }

      final pageBlocks = _readSlide(doc.rootElement, i + 1);
      if (i > 0) {
        // 页与页之间留出视觉间隔。
        blocks.add(const ParagraphBlock([InlineRun('')]));
      }
      blocks.addAll(pageBlocks);
    }

    return DocModel(blocks: blocks);
  }

  static List<String> _slideOrder(Archive archive) {
    final paths = <String>[];
    final presentation = _findEntry(archive, 'ppt/presentation.xml');
    final rels = _findEntry(archive, 'ppt/_rels/presentation.xml.rels');

    if (presentation != null && rels != null) {
      try {
        final relDoc = XmlDocument.parse(
          utf8.decode(rels.content as List<int>, allowMalformed: true),
        );
        final targets = <String, String>{};
        for (final rel in descendants(relDoc.rootElement, 'Relationship')) {
          final id = attr(rel, 'Id');
          final target = attr(rel, 'Target');
          if (id != null && target != null) targets[id] = target;
        }
        final presDoc = XmlDocument.parse(
          utf8.decode(presentation.content as List<int>, allowMalformed: true),
        );
        for (final slideId in descendants(presDoc.rootElement, 'sldId')) {
          final relId = _relationshipId(slideId);
          final target = relId == null ? null : targets[relId];
          if (target != null) {
            paths.add(_normalizeSlidePath(target));
          }
        }
      } catch (_) {
        // 回退到文件名排序。
      }
    }

    if (paths.isEmpty) {
      final slideFiles = archive.files
          .where((f) =>
              RegExp(r'^ppt/slides/slide\d+\.xml$', caseSensitive: false)
                  .hasMatch(f.name))
          .toList()
        ..sort((a, b) => _slideNumber(a.name).compareTo(_slideNumber(b.name)));
      paths.addAll(slideFiles.map((f) => f.name));
    }
    return paths;
  }

  static String? _relationshipId(XmlElement element) {
    for (final attribute in element.attributes) {
      if (attribute.name.local == 'id' && attribute.name.prefix == 'r') {
        return attribute.value;
      }
    }
    for (final attribute in element.attributes) {
      if (attribute.name.local == 'id') return attribute.value;
    }
    return null;
  }

  static String _normalizeSlidePath(String target) {
    var path = target.replaceAll('\\', '/');
    if (path.startsWith('/')) return path.substring(1);
    if (path.startsWith('ppt/')) return path;
    return 'ppt/$path';
  }

  static int _slideNumber(String name) {
    final match = RegExp(r'slide(\d+)\.xml$').firstMatch(name);
    return match == null ? 0 : int.tryParse(match.group(1)!) ?? 0;
  }

  static ArchiveFile? _findEntry(Archive archive, String name) {
    final lower = name.toLowerCase();
    for (final file in archive.files) {
      if (file.name.toLowerCase() == lower) return file;
    }
    return null;
  }

  static List<DocBlock> _readSlide(XmlElement root, int pageNumber) {
    final blocks = <DocBlock>[HeadingBlock(1, [InlineRun('第 $pageNumber 页')])];
    final shapes = descendants(root, 'sp').toList();
    final parsed = <DocBlock>[];

    for (final shape in shapes) {
      final txBody = firstChildElement(shape, 'txBody');
      if (txBody == null) continue;

      final isTitle = _isTitlePlaceholder(shape);
      final paragraphs = _readTextBody(txBody);
      for (final paragraph in paragraphs) {
        final text = paragraph.text;
        if (text.trim().isEmpty) continue;
        if (isTitle) {
          parsed.add(HeadingBlock(2, [InlineRun(text, bold: true)]));
        } else if (paragraph.bullet) {
          parsed.add(ListBlock(ordered: paragraph.ordered, items: [paragraph.runs]));
        } else {
          parsed.add(ParagraphBlock(paragraph.runs));
        }
      }
    }

    for (final table in descendants(root, 'tbl')) {
      final tableBlock = _readTable(table);
      if (tableBlock != null) parsed.add(tableBlock);
    }

    // 相邻的列表项合并成一个列表块。
    final merged = <DocBlock>[];
    for (final block in parsed) {
      if (block is ListBlock &&
          merged.isNotEmpty &&
          merged.last is ListBlock &&
          (merged.last as ListBlock).ordered == block.ordered) {
        final last = merged.removeLast() as ListBlock;
        merged.add(ListBlock(
          ordered: last.ordered,
          items: [...last.items, ...block.items],
        ));
      } else {
        merged.add(block);
      }
    }

    if (merged.isEmpty) {
      merged.add(const ParagraphBlock([InlineRun('（本页无文字内容）')]));
    }
    blocks.addAll(merged);
    return blocks;
  }

  static bool _isTitlePlaceholder(XmlElement shape) {
    final ph = firstDescendant(shape, 'ph');
    if (ph == null) return false;
    final type = attr(ph, 'type');
    return type == 'title' || type == 'ctrTitle';
  }

  static List<_Paragraph> _readTextBody(XmlElement txBody) {
    final result = <_Paragraph>[];
    for (final paragraph in childElements(txBody, 'p')) {
      final runs = <InlineRun>[];
      var bullet = false;
      var ordered = false;

      final pPr = firstChildElement(paragraph, 'pPr');
      if (pPr != null) {
        bullet = firstChildElement(pPr, 'buChar') != null ||
            firstChildElement(pPr, 'buAutoNum') != null;
        ordered = firstChildElement(pPr, 'buAutoNum') != null;
      }

      for (final child in paragraph.childElements) {
        switch (child.name.local) {
          case 'r':
            final text = firstChildElement(child, 't')?.innerText ?? '';
            if (text.isNotEmpty) {
              final bold = firstChildElement(child, 'rPr') != null &&
                  attr(firstChildElement(child, 'rPr')!, 'b') == '1';
              runs.add(InlineRun(text, bold: bold));
            }
          case 'fld':
            final text = firstChildElement(child, 't')?.innerText ?? '';
            if (text.isNotEmpty) runs.add(InlineRun(text));
          case 'br':
            runs.add(const InlineRun('\n'));
          default:
            break;
        }
      }

      final text = runs.map((r) => r.text).join();
      if (text.trim().isEmpty) continue;
      result.add(_Paragraph(runs, text, bullet, ordered));
    }
    return result;
  }

  static TableBlock? _readTable(XmlElement table) {
    final rows = <List<String>>[];
    for (final tr in descendants(table, 'tr')) {
      final cells = <String>[];
      for (final tc in childElements(tr, 'tc')) {
        final texts = <String>[];
        for (final paragraph in descendants(tc, 'p')) {
          final text = descendants(paragraph, 't')
              .map((t) => t.innerText)
              .join()
              .trim();
          if (text.isNotEmpty) texts.add(text);
        }
        cells.add(texts.join(' '));
      }
      if (cells.isNotEmpty) rows.add(cells);
    }
    if (rows.isEmpty) return null;
    return TableBlock(rows, headerRow: rows.length > 1);
  }
}

class _Paragraph {
  _Paragraph(this.runs, this.text, this.bullet, this.ordered);

  final List<InlineRun> runs;
  final String text;
  final bool bullet;
  final bool ordered;
}
