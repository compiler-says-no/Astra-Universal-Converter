/// 转换内核的中间文档模型。
///
/// 所有输入格式先解析为 [DocModel]（流式文档）或 [WorkbookModel]（表格），
/// 再由各输出渲染器生成目标格式，避免 N×N 个转换器。
library;

import 'dart:typed_data';

/// 段落水平对齐方式。
enum DocTextAlign { left, center, right, justify }

class InlineRun {
  const InlineRun(
    this.text, {
    this.bold = false,
    this.italic = false,
    this.code = false,
    this.underline = false,
    this.strike = false,
    this.superscript = false,
    this.subscript = false,
    this.color,
    this.highlight,
    this.fontSize,
    this.footnoteRef,
  });

  final String text;
  final bool bold;
  final bool italic;
  final bool code;
  final bool underline;
  final bool strike;
  final bool superscript;
  final bool subscript;

  /// 文字颜色，0xAARRGGBB；null 表示继承/默认。
  final int? color;

  /// 背景高亮色，0xAARRGGBB。
  final int? highlight;

  /// 字号（像素）；null 表示默认。
  final double? fontSize;

  /// 脚注引用编号（从 1 开始）；null 表示普通文本。
  final int? footnoteRef;

  bool get hasStyle =>
      bold ||
      italic ||
      code ||
      underline ||
      strike ||
      superscript ||
      subscript ||
      color != null ||
      highlight != null ||
      fontSize != null ||
      footnoteRef != null;

  bool sameFormat(InlineRun other) =>
      bold == other.bold &&
      italic == other.italic &&
      code == other.code &&
      underline == other.underline &&
      strike == other.strike &&
      superscript == other.superscript &&
      subscript == other.subscript &&
      color == other.color &&
      highlight == other.highlight &&
      fontSize == other.fontSize &&
      footnoteRef == other.footnoteRef;

  InlineRun copyWith({
    String? text,
    bool? bold,
    bool? italic,
    bool? code,
    bool? underline,
    bool? strike,
    bool? superscript,
    bool? subscript,
    int? color,
    int? highlight,
    double? fontSize,
    int? footnoteRef,
  }) {
    return InlineRun(
      text ?? this.text,
      bold: bold ?? this.bold,
      italic: italic ?? this.italic,
      code: code ?? this.code,
      underline: underline ?? this.underline,
      strike: strike ?? this.strike,
      superscript: superscript ?? this.superscript,
      subscript: subscript ?? this.subscript,
      color: color ?? this.color,
      highlight: highlight ?? this.highlight,
      fontSize: fontSize ?? this.fontSize,
      footnoteRef: footnoteRef ?? this.footnoteRef,
    );
  }

  @override
  String toString() => text;
}

String runsToPlainText(List<InlineRun> runs) => runs.map((r) => r.text).join();

sealed class DocBlock {
  const DocBlock();
}

class HeadingBlock extends DocBlock {
  const HeadingBlock(this.level, this.runs, {this.align});

  final int level; // 1..6
  final List<InlineRun> runs;
  final DocTextAlign? align;
}

class ParagraphBlock extends DocBlock {
  const ParagraphBlock(
    this.runs, {
    this.quote = false,
    this.align,
    this.indent = 0,
  });

  final List<InlineRun> runs;
  final bool quote;
  final DocTextAlign? align;

  /// 首行缩进，单位为 em；0 表示不缩进。
  final double indent;
}

class ListBlock extends DocBlock {
  const ListBlock({required this.ordered, required this.items});

  final bool ordered;
  final List<List<InlineRun>> items;
}

class TableBlock extends DocBlock {
  const TableBlock(this.rows, {this.headerRow = true});

  final List<List<String>> rows;
  final bool headerRow;
}

class CodeBlock extends DocBlock {
  const CodeBlock(this.text, {this.language});

  final String text;
  final String? language;
}

/// 内嵌图片块。
///
/// 图片以原始字节保存在内存中，由各输出格式决定嵌入方式；
/// [mimeType] 用于声明媒体类型，[width] 为期望显示宽度（像素）。
class ImageBlock extends DocBlock {
  const ImageBlock(
    this.data, {
    this.mimeType = 'image/png',
    this.alt = '',
    this.caption,
    this.width,
  });

  final Uint8List data;
  final String mimeType;
  final String alt;
  final String? caption;
  final double? width;

  String get description => alt.trim().isNotEmpty ? alt.trim() : '图片';
}

/// 媒体类型。
enum MediaKind { audio, video }

/// 内嵌音频/视频块。
///
/// 与图片一样以原始字节保存在内存中，由输出格式决定嵌入或降级为占位文字。
class MediaBlock extends DocBlock {
  const MediaBlock(
    this.data, {
    required this.kind,
    required this.mimeType,
    this.title = '',
  });

  final Uint8List data;
  final MediaKind kind;
  final String mimeType;
  final String title;

  String get description {
    final label = kind == MediaKind.audio ? '音频' : '视频';
    final name = title.trim();
    return name.isEmpty ? label : '$label：$name';
  }
}

/// 强制分页块。用于保留 PDF 等带有明确页边界的来源的分页信息。
class PageBreakBlock extends DocBlock {
  const PageBreakBlock();
}

/// 脚注/尾注块，[number] 与正文中的上标引用一一对应。
class FootnoteBlock extends DocBlock {
  const FootnoteBlock(this.number, this.runs);

  final int number;
  final List<InlineRun> runs;
}

class DocModel {
  DocModel({
    this.title = '',
    List<DocBlock>? blocks,
    List<String>? notices,
  })  : blocks = blocks ?? <DocBlock>[],
        notices = notices ?? <String>[];

  final String title;
  final List<DocBlock> blocks;

  /// 解析阶段产生的说明（脚本被忽略、媒体过大等），由转换入口汇总给调用方。
  final List<String> notices;

  bool get isEmpty => blocks.isEmpty;

  /// 去掉所有结构后的纯文本，用于退化输出与预览。
  String toPlainText() {
    final buffer = StringBuffer();
    for (final block in blocks) {
      switch (block) {
        case HeadingBlock():
          buffer.writeln(runsToPlainText(block.runs));
          buffer.writeln();
        case ParagraphBlock():
          buffer.writeln(runsToPlainText(block.runs));
          buffer.writeln();
        case ListBlock():
          for (var i = 0; i < block.items.length; i++) {
            final marker = block.ordered ? '${i + 1}. ' : '• ';
            buffer.writeln('$marker${runsToPlainText(block.items[i])}');
          }
          buffer.writeln();
        case TableBlock():
          for (final row in block.rows) {
            buffer.writeln(row.join('\t'));
          }
          buffer.writeln();
        case CodeBlock():
          buffer.writeln(block.text);
          buffer.writeln();
        case ImageBlock():
          buffer.writeln('[图片：${block.description}]');
          buffer.writeln();
        case MediaBlock():
          buffer.writeln('[${block.description}]');
          buffer.writeln();
        case PageBreakBlock():
          buffer.writeln();
        case FootnoteBlock():
          buffer.writeln('[脚注 ${block.number}] ${runsToPlainText(block.runs)}');
          buffer.writeln();
      }
    }
    return buffer.toString().trimRight();
  }
}

class SheetModel {
  SheetModel(this.name, this.rows);

  final String name;
  final List<List<String>> rows;

  int get maxColumns =>
      rows.fold<int>(0, (max, row) => row.length > max ? row.length : max);

  bool get isEmpty => rows.every((row) => row.every((cell) => cell.isEmpty));
}

class WorkbookModel {
  WorkbookModel(List<SheetModel> sheets)
      : sheets = sheets.isEmpty ? [SheetModel('Sheet1', [])] : sheets;

  final List<SheetModel> sheets;

  SheetModel get first => sheets.first;

  bool get isEmpty => sheets.every((sheet) => sheet.isEmpty);
}
