import '../models.dart';
import 'pdf_text_extractor.dart';

/// 把带位置与字号的 PDF 文本行重建为 [DocModel]。
///
/// 这是“近似版面重建”：按字号推断标题层级，按行距与缩进合并段落，
/// 保留页边界；不还原表格线、图片、浮动对象与精确坐标。
class PdfLayoutReader {
  static DocModel read(List<PdfPageText> pages, String title) {
    final blocks = <DocBlock>[];
    final bodySize = _bodySize(pages);
    for (var index = 0; index < pages.length; index++) {
      final lines = pages[index].lines;
      final hasText = lines.any((line) => line.text.trim().isNotEmpty);
      if (!hasText) continue;
      if (blocks.isNotEmpty) blocks.add(const PageBreakBlock());
      _appendPage(lines, bodySize, blocks);
    }
    return DocModel(title: title, blocks: blocks);
  }

  /// 以所有文本行的字号中位数作为正文字号。
  static double _bodySize(List<PdfPageText> pages) {
    final sizes = <double>[];
    for (final page in pages) {
      for (final line in page.lines) {
        if (line.text.trim().isEmpty) continue;
        sizes.add(line.fontSize);
      }
    }
    if (sizes.isEmpty) return 10;
    sizes.sort();
    return sizes[sizes.length ~/ 2];
  }

  static void _appendPage(
    List<PdfTextLine> lines,
    double bodySize,
    List<DocBlock> blocks,
  ) {
    final buffer = <PdfTextLine>[];
    double? lastY;

    void flush() {
      if (buffer.isEmpty) return;
      blocks.add(_paragraph(buffer));
      buffer.clear();
      lastY = null;
    }

    for (final line in lines) {
      final text = line.text.trim();
      if (text.isEmpty) continue;

      final level = _headingLevel(line.fontSize, bodySize, text);
      if (level != null) {
        flush();
        blocks.add(HeadingBlock(level, [InlineRun(text, bold: true)]));
        continue;
      }

      if (buffer.isNotEmpty && lastY != null) {
        final gap = (lastY! - line.y).abs();
        final indentDiff = (line.x - buffer.first.x).abs();
        final newParagraph = gap > bodySize * 1.9 ||
            indentDiff > bodySize * 1.5 ||
            _endsParagraph(buffer.last.text);
        if (newParagraph) flush();
      }
      buffer.add(line);
      lastY = line.y;
    }
    flush();
  }

  static int? _headingLevel(double size, double bodySize, String text) {
    if (text.length > 60) return null;
    final ratio = size / bodySize;
    if (ratio >= 1.8) return 1;
    if (ratio >= 1.45) return 2;
    if (ratio >= 1.2) return 3;
    return null;
  }

  static ParagraphBlock _paragraph(List<PdfTextLine> lines) {
    final runs = <InlineRun>[];
    for (var index = 0; index < lines.length; index++) {
      final line = lines[index];
      if (index > 0 && _needsSpace(runs.last.text, line.text)) {
        runs.add(const InlineRun(' '));
      }
      runs.add(InlineRun(line.text, bold: line.bold));
    }
    return ParagraphBlock(runs);
  }

  /// 中文之间以及标点前不补空格，西文之间补空格。
  static bool _needsSpace(String previous, String next) {
    if (previous.isEmpty || next.isEmpty) return false;
    if (previous.endsWith(' ')) return false;
    final prev = previous.runes.last;
    final first = next.runes.first;
    if (_isCjk(prev) || _isCjk(first)) return false;
    if (_isPunctuation(first)) return false;
    return true;
  }

  static bool _endsParagraph(String text) {
    if (text.isEmpty) return false;
    const endings = ['。', '！', '？', '.', '!', '?', '：', ':'];
    return endings.any(text.endsWith);
  }

  static bool _isPunctuation(int rune) {
    const punctuation = [
      0x2C, 0x2E, 0x3A, 0x3B, 0x3F, 0x21, 0x29, 0x5D, 0x7D, //
      0xFF0C, 0x3002, 0xFF1A, 0xFF1B, 0xFF1F, 0xFF01, 0xFF09,
    ];
    return punctuation.contains(rune);
  }

  static bool _isCjk(int rune) =>
      rune >= 0x2E80 || (rune >= 0x3000 && rune <= 0x303F);
}
