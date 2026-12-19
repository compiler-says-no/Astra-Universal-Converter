import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../internal/xml_utils.dart';
import '../models.dart';

/// 读取 .docx：解压 OOXML，解析段落、标题、列表、表格、内嵌图片与常用
/// 字符/段落样式。图表、文本框等复杂对象仍不在解析范围内。
class DocxReader {
  static DocModel read(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final documentEntry = _findEntry(archive, 'word/document.xml');
    if (documentEntry == null) {
      throw const FormatException('不是有效的 Word 文档：缺少 word/document.xml');
    }

    final document = XmlDocument.parse(
      utf8.decode(documentEntry.content as List<int>, allowMalformed: true),
    );
    final body = firstDescendant(document.rootElement, 'body');
    if (body == null) {
      throw const FormatException('Word 文档结构异常：缺少 body');
    }

    final styleHeadings = _readHeadingStyles(archive);
    final orderedNumbers = _readNumbering(archive);
    final relationships = _readRelationships(archive);

    final blocks = <DocBlock>[];
    ListBlock? pendingList;

    void flushList() {
      if (pendingList != null) {
        blocks.add(pendingList!);
        pendingList = null;
      }
    }

    for (final child in body.childElements) {
      switch (child.name.local) {
        case 'p':
          final info = _readParagraph(child, styleHeadings, relationships, archive);
          if (info.runs.every((r) => r.text.trim().isEmpty) &&
              info.headingLevel == null &&
              info.images.isEmpty) {
            continue;
          }

          if (info.numId != null) {
            flushList();
            final ordered = orderedNumbers[info.numId] ?? false;
            final item = info.runs.isEmpty
                ? <InlineRun>[const InlineRun(' ')]
                : info.runs;
            if (pendingList == null || pendingList!.ordered != ordered) {
              flushList();
              pendingList = ListBlock(ordered: ordered, items: [item]);
            } else {
              pendingList!.items.add(item);
            }
            if (info.images.isNotEmpty) {
              flushList();
              blocks.addAll(info.images);
            }
          } else {
            flushList();
            final level = info.headingLevel;
            if (level != null) {
              blocks.add(HeadingBlock(level, info.runs, align: info.align));
            } else {
              blocks.add(ParagraphBlock(
                info.runs,
                align: info.align,
                indent: info.firstLineIndentEm,
              ));
            }
            blocks.addAll(info.images);
          }
        case 'tbl':
          flushList();
          final table = _readTable(child, relationships, archive);
          if (table != null) blocks.add(table);
        case 'sdt':
          // 内容控件：向下取 sdtContent 中的段落与表格。
          final content = firstChildElement(child, 'sdtContent');
          if (content != null) {
            for (final inner in content.childElements) {
              if (inner.name.local == 'p') {
                final info =
                    _readParagraph(inner, styleHeadings, relationships, archive);
                if (info.runs.any((r) => r.text.trim().isNotEmpty) ||
                    info.images.isNotEmpty) {
                  flushList();
                  final level = info.headingLevel;
                  if (level == null) {
                    blocks.add(ParagraphBlock(
                      info.runs,
                      align: info.align,
                      indent: info.firstLineIndentEm,
                    ));
                  } else {
                    blocks.add(HeadingBlock(level, info.runs, align: info.align));
                  }
                  blocks.addAll(info.images);
                }
              } else if (inner.name.local == 'tbl') {
                flushList();
                final table = _readTable(inner, relationships, archive);
                if (table != null) blocks.add(table);
              }
            }
          }
        default:
          break;
      }
    }
    flushList();

    String title = '';
    final coreEntry = _findEntry(archive, 'docProps/core.xml');
    if (coreEntry != null) {
      try {
        final core = XmlDocument.parse(
          utf8.decode(coreEntry.content as List<int>, allowMalformed: true),
        );
        title = firstDescendant(core.rootElement, 'title')?.innerText.trim() ?? '';
      } catch (_) {
        // 属性文件损坏不影响正文。
      }
    }

    return DocModel(title: title, blocks: blocks);
  }

  static ArchiveFile? _findEntry(Archive archive, String name) {
    final lower = name.toLowerCase();
    for (final file in archive.files) {
      if (file.name.toLowerCase() == lower) return file;
    }
    return null;
  }

  static Map<String, int> _readHeadingStyles(Archive archive) {
    final result = <String, int>{};
    final entry = _findEntry(archive, 'word/styles.xml');
    if (entry == null) return result;

    try {
      final doc = XmlDocument.parse(
        utf8.decode(entry.content as List<int>, allowMalformed: true),
      );
      for (final style in descendants(doc.rootElement, 'style')) {
        final styleId = attr(style, 'styleId');
        if (styleId == null) continue;
        final name = childAttr(style, 'name', 'val') ?? '';
        final level = _headingLevelFromName(name) ??
            _headingLevelFromName(styleId);
        if (level != null) result[styleId] = level;
      }
    } catch (_) {
      // 样式解析失败时仍可按 outlineLvl 识别标题。
    }
    return result;
  }

  static int? _headingLevelFromName(String name) {
    final normalized = name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    if (normalized == 'title' || normalized == '标题') return 1;
    final match = RegExp(r'(?:heading|标题)\s*([1-9])').firstMatch(normalized);
    if (match != null) {
      return int.parse(match.group(1)!).clamp(1, 6);
    }
    return null;
  }

  static Map<String, bool> _readNumbering(Archive archive) {
    final result = <String, bool>{};
    final entry = _findEntry(archive, 'word/numbering.xml');
    if (entry == null) return result;

    try {
      final doc = XmlDocument.parse(
        utf8.decode(entry.content as List<int>, allowMalformed: true),
      );
      final abstractFormats = <String, String>{};
      for (final abstractNum in descendants(doc.rootElement, 'abstractNum')) {
        final id = attr(abstractNum, 'abstractNumId');
        if (id == null) continue;
        final firstLevel = firstDescendant(abstractNum, 'lvl');
        if (firstLevel == null) continue;
        abstractFormats[id] = childAttr(firstLevel, 'numFmt', 'val') ?? 'bullet';
      }

      for (final num in descendants(doc.rootElement, 'num')) {
        final numId = attr(num, 'numId');
        final abstractId = childAttr(num, 'abstractNumId', 'val');
        if (numId == null || abstractId == null) continue;
        final format = abstractFormats[abstractId] ?? 'bullet';
        result[numId] = format != 'bullet' && format != 'none';
      }
    } catch (_) {
      // 编号解析失败时列表按无序处理。
    }
    return result;
  }

  static _ParagraphInfo _readParagraph(
    XmlElement paragraph,
    Map<String, int> styleHeadings,
    Map<String, String> relationships,
    Archive archive,
  ) {
    final runs = <InlineRun>[];
    final images = <ImageBlock>[];
    int? headingLevel;
    String? numId;
    DocTextAlign? align;
    var firstLineIndentEm = 0.0;

    final pPr = firstChildElement(paragraph, 'pPr');
    if (pPr != null) {
      final styleId = childAttr(pPr, 'pStyle', 'val');
      if (styleId != null) {
        headingLevel = styleHeadings[styleId];
      }
      final outline = childAttr(pPr, 'outlineLvl', 'val');
      if (outline != null) {
        final level = int.tryParse(outline);
        if (level != null && level >= 0 && level <= 8) {
          headingLevel ??= (level + 1).clamp(1, 6);
        }
      }
      final numPr = firstChildElement(pPr, 'numPr');
      if (numPr != null) {
        numId = childAttr(numPr, 'numId', 'val');
      }
      align = _textAlign(childAttr(pPr, 'jc', 'val'));
      final indent = firstChildElement(pPr, 'ind');
      if (indent != null) {
        final twips = int.tryParse(attr(indent, 'firstLine') ?? '');
        if (twips != null && twips > 0) {
          firstLineIndentEm = (twips / 240).clamp(0, 8).toDouble();
        }
      }
    }

    for (final child in paragraph.childElements) {
      _collectRuns(child, runs, images, relationships, archive);
    }

    // 合并相邻同格式片段，减少后续输出碎片。
    final merged = <InlineRun>[];
    for (final run in runs) {
      if (run.text.isEmpty) continue;
      if (merged.isNotEmpty && merged.last.sameFormat(run)) {
        merged[merged.length - 1] = merged.last.copyWith(
          text: merged.last.text + run.text,
        );
      } else {
        merged.add(run);
      }
    }

    return _ParagraphInfo(
      merged,
      headingLevel,
      numId,
      align: align,
      firstLineIndentEm: firstLineIndentEm,
      images: images,
    );
  }

  static void _collectRuns(
    XmlNode node,
    List<InlineRun> output,
    List<ImageBlock> images,
    Map<String, String> relationships,
    Archive archive,
  ) {
    if (node is! XmlElement) return;
    switch (node.name.local) {
      case 'r':
        _readRun(node, output, images, relationships, archive);
      case 'drawing' || 'pict':
        _readImage(node, images, relationships, archive);
      case 'hyperlink' || 'smartTag' || 'ins' || 'fldSimple' || 'sdt' || 'sdtContent':
        for (final child in node.childElements) {
          _collectRuns(child, output, images, relationships, archive);
        }
      default:
        break;
    }
  }

  static void _readRun(
    XmlElement run,
    List<InlineRun> output,
    List<ImageBlock> images,
    Map<String, String> relationships,
    Archive archive,
  ) {
    var bold = false;
    var italic = false;
    var code = false;
    var underline = false;
    var strike = false;
    var superscript = false;
    var subscript = false;
    int? color;
    int? highlight;
    double? fontSize;

    final rPr = firstChildElement(run, 'rPr');
    if (rPr != null) {
      bold = elementIsOn(firstChildElement(rPr, 'b'));
      italic = elementIsOn(firstChildElement(rPr, 'i'));
      final style = childAttr(rPr, 'rStyle', 'val')?.toLowerCase() ?? '';
      code = style.contains('code') || style.contains('html');

      final underlineElement = firstChildElement(rPr, 'u');
      if (underlineElement != null) {
        final value = (attr(underlineElement, 'val') ?? 'single').toLowerCase();
        underline = value != 'none';
      }
      strike = elementIsOn(firstChildElement(rPr, 'strike')) ||
          elementIsOn(firstChildElement(rPr, 'dstrike'));
      final vertical = childAttr(rPr, 'vertAlign', 'val')?.toLowerCase();
      superscript = vertical == 'superscript';
      subscript = vertical == 'subscript';

      color = _parseHexColor(childAttr(rPr, 'color', 'val'));
      highlight = _namedColor(childAttr(rPr, 'highlight', 'val')) ??
          _parseHexColor(childAttr(rPr, 'shd', 'fill'));
      final halfPoints = int.tryParse(childAttr(rPr, 'sz', 'val') ?? '');
      if (halfPoints != null && halfPoints > 0) {
        // 半磅 → 像素：halfPoints / 2 * 96 / 72。
        fontSize = (halfPoints * 2 / 3).clamp(6, 96).toDouble();
      }
    }

    final buffer = StringBuffer();
    for (final child in run.childElements) {
      switch (child.name.local) {
        case 't':
          buffer.write(child.innerText);
        case 'tab':
          buffer.write('\t');
        case 'br' || 'cr':
          buffer.write('\n');
        case 'noBreakHyphen':
          buffer.write('-');
        case 'drawing' || 'pict':
          _readImage(child, images, relationships, archive);
        default:
          break;
      }
    }
    if (buffer.isNotEmpty) {
      output.add(InlineRun(
        buffer.toString(),
        bold: bold,
        italic: italic,
        code: code,
        underline: underline,
        strike: strike,
        superscript: superscript,
        subscript: subscript,
        color: color,
        highlight: highlight,
        fontSize: fontSize,
      ));
    }
  }

  static void _readImage(
    XmlElement node,
    List<ImageBlock> images,
    Map<String, String> relationships,
    Archive archive,
  ) {
    final blip = firstDescendant(node, 'blip');
    final embed = blip == null ? null : attr(blip, 'embed');
    if (embed == null) return;
    final target = relationships[embed];
    if (target == null) return;
    final entry = _findEntry(archive, target);
    if (entry == null) return;
    final data = Uint8List.fromList(entry.content as List<int>);
    if (data.isEmpty) return;
    images.add(ImageBlock(
      data,
      mimeType: _mimeTypeOf(target),
      alt: '',
    ));
  }

  static DocTextAlign? _textAlign(String? value) {
    return switch (value) {
      'center' => DocTextAlign.center,
      'right' || 'end' => DocTextAlign.right,
      'both' || 'justify' => DocTextAlign.justify,
      'left' || 'start' => DocTextAlign.left,
      _ => null,
    };
  }

  static int? _parseHexColor(String? value) {
    if (value == null) return null;
    final text = value.trim().replaceFirst('#', '');
    if (text.length == 3) {
      final expanded = text.split('').map((char) => '$char$char').join();
      return _parseHexColor(expanded);
    }
    if (text.length != 6) return null;
    final parsed = int.tryParse(text, radix: 16);
    return parsed == null ? null : 0xFF000000 | parsed;
  }

  static int? _namedColor(String? value) {
    if (value == null) return null;
    const colors = {
      'black': 0xFF000000,
      'white': 0xFFFFFFFF,
      'red': 0xFFFF0000,
      'green': 0xFF00FF00,
      'blue': 0xFF0000FF,
      'yellow': 0xFFFFFF00,
      'cyan': 0xFF00FFFF,
      'magenta': 0xFFFF00FF,
      'darkblue': 0xFF000080,
      'darkcyan': 0xFF008080,
      'darkgreen': 0xFF008000,
      'darkmagenta': 0xFF800080,
      'darkred': 0xFF800000,
      'darkyellow': 0xFF808000,
      'darkgray': 0xFF808080,
      'lightgray': 0xFFC0C0C0,
    };
    return colors[value.toLowerCase()];
  }

  static Map<String, String> _readRelationships(Archive archive) {
    final result = <String, String>{};
    final entry = _findEntry(archive, 'word/_rels/document.xml.rels');
    if (entry == null) return result;
    try {
      final doc = XmlDocument.parse(
        utf8.decode(entry.content as List<int>, allowMalformed: true),
      );
      for (final rel in descendants(doc.rootElement, 'Relationship')) {
        final id = rel.getAttribute('Id') ?? rel.getAttribute('id');
        var target = rel.getAttribute('Target') ?? rel.getAttribute('target');
        if (id == null || target == null || target.trim().isEmpty) continue;
        if (target.contains('://')) continue;
        target = target.startsWith('/') ? target.substring(1) : 'word/$target';
        result[id] = p.posix.normalize(target);
      }
    } catch (_) {
      // 关系文件损坏时图片不可用，不影响正文。
    }
    return result;
  }

  static String _mimeTypeOf(String path) {
    switch (p.posix.extension(path).toLowerCase()) {
      case '.png':
        return 'image/png';
      case '.jpg' || '.jpeg' || '.jpe':
        return 'image/jpeg';
      case '.gif':
        return 'image/gif';
      case '.webp':
        return 'image/webp';
      case '.svg':
        return 'image/svg+xml';
      default:
        return 'application/octet-stream';
    }
  }

  static TableBlock? _readTable(
    XmlElement table,
    Map<String, String> relationships,
    Archive archive,
  ) {
    final rows = <List<String>>[];
    var headerRow = false;

    final tableRows =
        table.childElements.where((e) => e.name.local == 'tr').toList();
    for (var r = 0; r < tableRows.length; r++) {
      final tr = tableRows[r];
      if (r == 0) {
        final trPr = firstChildElement(tr, 'trPr');
        headerRow = elementIsOn(
          trPr == null ? null : firstChildElement(trPr, 'tblHeader'),
        );
      }
      final cells = <String>[];
      for (final tc in tr.childElements.where((e) => e.name.local == 'tc')) {
        final cellParagraphs = <String>[];
        for (final paragraph
            in tc.childElements.where((e) => e.name.local == 'p')) {
          final text = _readParagraph(
            paragraph,
            const <String, int>{},
            relationships,
            archive,
          )
              .runs
              .map((run) => run.text)
              .join()
              .trim();
          if (text.isNotEmpty) cellParagraphs.add(text);
        }
        cells.add(cellParagraphs.join(' '));
      }
      if (cells.isNotEmpty) rows.add(cells);
    }

    if (rows.isEmpty) return null;
    // 表格首行常是表头；无显式标记时也按表头处理，输出更自然。
    return TableBlock(rows, headerRow: headerRow || rows.length > 1);
  }
}

class _ParagraphInfo {
  _ParagraphInfo(
    this.runs,
    this.headingLevel,
    this.numId, {
    this.align,
    this.firstLineIndentEm = 0,
    List<ImageBlock>? images,
  }) : images = images ?? const [];

  final List<InlineRun> runs;
  final int? headingLevel;
  final String? numId;
  final DocTextAlign? align;
  final double firstLineIndentEm;
  final List<ImageBlock> images;
}
