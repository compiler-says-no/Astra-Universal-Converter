import '../models.dart';

/// 轻量 Markdown 解析：标题、段落、列表、引用、代码块、GFM 表格与常用行内样式。
class MarkdownReader {
  static DocModel read(String input) {
    final lines = input
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n');
    final blocks = <DocBlock>[];
    var i = 0;

    while (i < lines.length) {
      final line = lines[i];
      final trimmed = line.trim();

      if (trimmed.isEmpty) {
        i++;
        continue;
      }

      // 围栏代码块
      final fence = RegExp(r'^```+\s*(\S*)').firstMatch(trimmed);
      if (fence != null) {
        final language = fence.group(1)?.isEmpty == true ? null : fence.group(1);
        final code = <String>[];
        i++;
        while (i < lines.length && !lines[i].trim().startsWith('```')) {
          code.add(lines[i]);
          i++;
        }
        if (i < lines.length) i++;
        blocks.add(CodeBlock(code.join('\n'), language: language));
        continue;
      }

      // ATX 标题
      final heading = RegExp(r'^(#{1,6})\s+(.*?)\s*#*\s*$').firstMatch(line);
      if (heading != null) {
        blocks.add(HeadingBlock(
          heading.group(1)!.length,
          _inline(heading.group(2)!),
        ));
        i++;
        continue;
      }

      // GFM 表格
      if (trimmed.contains('|') &&
          i + 1 < lines.length &&
          _isTableSeparator(lines[i + 1])) {
        final header = _splitRow(trimmed);
        i += 2;
        final rows = <List<String>>[header];
        while (i < lines.length &&
            lines[i].contains('|') &&
            lines[i].trim().isNotEmpty) {
          rows.add(_splitRow(lines[i].trim()));
          i++;
        }
        blocks.add(TableBlock(rows));
        continue;
      }

      // 列表
      final listMatch = RegExp(r'^(\s*)([-*+]|\d+[.)])\s+(.*)$').firstMatch(line);
      if (listMatch != null) {
        final ordered = RegExp(r'\d').hasMatch(listMatch.group(2)!);
        final items = <List<InlineRun>>[];
        while (i < lines.length) {
          final match =
              RegExp(r'^(\s*)([-*+]|\d+[.)])\s+(.*)$').firstMatch(lines[i]);
          if (match == null) break;
          items.add(_inline(match.group(3)!));
          i++;
        }
        blocks.add(ListBlock(ordered: ordered, items: items));
        continue;
      }

      // 引用
      if (trimmed.startsWith('>')) {
        final quote = <String>[];
        while (i < lines.length && lines[i].trim().startsWith('>')) {
          quote.add(lines[i].trim().replaceFirst(RegExp(r'^>\s?'), ''));
          i++;
        }
        blocks.add(ParagraphBlock(_inline(quote.join(' ')), quote: true));
        continue;
      }

      // 分隔线
      if (RegExp(r'^([-*_]\s*){3,}$').hasMatch(trimmed)) {
        i++;
        continue;
      }

      // 独占一行的图片；仅 data URI 可直接解析，本地路径没有文件上下文。
      final imageMatch =
          RegExp(r'^!\[([^\]]*)\]\(\s*(data:image/[^)]+)\s*\)\s*$').firstMatch(trimmed);
      if (imageMatch != null) {
        final image = _imageBlock(imageMatch.group(1) ?? '', imageMatch.group(2)!);
        if (image != null) blocks.add(image);
        i++;
        continue;
      }

      // 普通段落：连续非空行合并，行尾两个空格保留换行。
      final paragraph = <String>[];
      while (i < lines.length) {
        final current = lines[i];
        final currentTrimmed = current.trim();
        if (currentTrimmed.isEmpty ||
            RegExp(r'^(#{1,6})\s+').hasMatch(currentTrimmed) ||
            RegExp(r'^(\s*)([-*+]|\d+[.)])\s+').hasMatch(current) ||
            currentTrimmed.startsWith('```') ||
            currentTrimmed.startsWith('>') ||
            (currentTrimmed.contains('|') &&
                i + 1 < lines.length &&
                _isTableSeparator(lines[i + 1]))) {
          break;
        }
        paragraph.add(current);
        i++;
      }
      if (paragraph.isNotEmpty) {
        final text = _joinParagraph(paragraph);
        final runs = _inline(text);
        if (runs.isNotEmpty) blocks.add(ParagraphBlock(runs));
      } else {
        i++;
      }
    }

    return DocModel(blocks: blocks);
  }

  static ImageBlock? _imageBlock(String alt, String source) {
    if (!source.startsWith('data:')) return null;
    try {
      final uri = Uri.parse(source);
      final data = uri.data;
      if (data == null || data.contentAsBytes().isEmpty) return null;
      return ImageBlock(
        data.contentAsBytes(),
        mimeType: data.mimeType,
        alt: alt.trim(),
      );
    } catch (_) {
      return null;
    }
  }

  static String _joinParagraph(List<String> lines) {
    final buffer = StringBuffer();
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (i > 0) {
        if (lines[i - 1].endsWith('  ')) {
          buffer.write('\n');
        } else {
          buffer.write(' ');
        }
      }
      buffer.write(line.trimLeft());
    }
    return buffer.toString();
  }

  static bool _isTableSeparator(String line) {
    final trimmed = line.trim();
    if (!trimmed.contains('-')) return false;
    return RegExp(r'^\|?[\s:\-|]+\|?$').hasMatch(trimmed);
  }

  static List<String> _splitRow(String row) {
    var text = row.trim();
    if (text.startsWith('|')) text = text.substring(1);
    if (text.endsWith('|')) text = text.substring(0, text.length - 1);
    final cells = <String>[];
    final buffer = StringBuffer();
    var escaped = false;
    for (final char in text.split('')) {
      if (escaped) {
        buffer.write(char);
        escaped = false;
        continue;
      }
      if (char == '\\') {
        escaped = true;
        continue;
      }
      if (char == '|') {
        cells.add(buffer.toString().trim());
        buffer.clear();
        continue;
      }
      buffer.write(char);
    }
    cells.add(buffer.toString().trim());
    return cells;
  }

  static List<InlineRun> _inline(String text) {
    final runs = <InlineRun>[];
    var i = 0;

    void addText(String value, {bool bold = false, bool italic = false, bool code = false}) {
      if (value.isEmpty) return;
      runs.add(InlineRun(value, bold: bold, italic: italic, code: code));
    }

    while (i < text.length) {
      final char = text[i];

      if (char == '\\' && i + 1 < text.length) {
        addText(text[i + 1]);
        i += 2;
        continue;
      }

      if (char == '`') {
        final fence = RegExp(r'^`+').firstMatch(text.substring(i))!.group(0)!;
        final end = text.indexOf(fence, i + fence.length);
        if (end > i) {
          addText(text.substring(i + fence.length, end).trim(), code: true);
          i = end + fence.length;
          continue;
        }
      }

      final boldMarker = text.startsWith('**', i) || text.startsWith('__', i);
      if (boldMarker) {
        final marker = text.substring(i, i + 2);
        final end = text.indexOf(marker, i + 2);
        if (end > i + 1) {
          final inner = text.substring(i + 2, end);
          runs.addAll(_inlineWithStyle(inner, bold: true));
          i = end + 2;
          continue;
        }
      }

      if (char == '*' || char == '_') {
        final end = text.indexOf(char, i + 1);
        if (end > i + 1 && !text.substring(i + 1, end).contains(' ')) {
          final inner = text.substring(i + 1, end);
          runs.addAll(_inlineWithStyle(inner, italic: true));
          i = end + 1;
          continue;
        }
      }

      // 图片与链接：只保留可读文字。
      final imageMatch = RegExp(r'!\[([^\]]*)\]\([^)]*\)').matchAsPrefix(text, i);
      if (imageMatch != null) {
        addText(imageMatch.group(1) ?? '');
        i += imageMatch.end;
        continue;
      }
      final linkMatch = RegExp(r'\[([^\]]*)\]\([^)]*\)').matchAsPrefix(text, i);
      if (linkMatch != null) {
        addText(linkMatch.group(1) ?? '');
        i += linkMatch.end;
        continue;
      }

      final next = _nextSpecial(text, i + 1);
      addText(text.substring(i, next));
      i = next;
    }
    return _merge(runs);
  }

  static List<InlineRun> _inlineWithStyle(
    String text, {
    bool bold = false,
    bool italic = false,
  }) {
    return _inline(text)
        .map((run) => run.copyWith(
              bold: run.bold || bold,
              italic: run.italic || italic,
            ))
        .toList();
  }

  static int _nextSpecial(String text, int start) {
    final specials = ['\\', '`', '*', '_', '[', '!'];
    for (var i = start; i < text.length; i++) {
      if (specials.contains(text[i])) return i;
    }
    return text.length;
  }

  static List<InlineRun> _merge(List<InlineRun> runs) {
    final merged = <InlineRun>[];
    for (final run in runs) {
      if (run.text.isEmpty) continue;
      if (merged.isNotEmpty && merged.last.sameFormat(run)) {
        merged.last = merged.last.copyWith(text: merged.last.text + run.text);
      } else {
        merged.add(run);
      }
    }
    return merged;
  }
}
