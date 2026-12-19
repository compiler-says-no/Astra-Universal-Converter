import 'dart:convert';

import '../models.dart';

/// 生成 CommonMark / GFM 风格的 Markdown。
class MarkdownWriter {
  static String write(DocModel model) {
    final buffer = StringBuffer();
    final notes = <String>[];
    for (final block in model.blocks) {
      switch (block) {
        case HeadingBlock():
          final level = block.level.clamp(1, 6);
          buffer.writeln('${'#' * level} ${_inline(block.runs)}');
          buffer.writeln();
        case ParagraphBlock():
          if (block.quote) {
            buffer.writeln('> ${_inline(block.runs).replaceAll('\n', '\n> ')}');
          } else {
            buffer.writeln(_inline(block.runs));
          }
          buffer.writeln();
        case ListBlock():
          for (var i = 0; i < block.items.length; i++) {
            final marker = block.ordered ? '${i + 1}.' : '-';
            buffer.writeln('$marker ${_inline(block.items[i])}');
          }
          buffer.writeln();
        case TableBlock():
          buffer.writeln(_table(block));
          buffer.writeln();
        case CodeBlock():
          final fence = block.text.contains('```') ? '````' : '```';
          final language = block.language ?? '';
          buffer.writeln('$fence$language');
          buffer.writeln(block.text);
          buffer.writeln(fence);
          buffer.writeln();
        case ImageBlock():
          final image = _image(block);
          if (image.isNotEmpty) {
            buffer.writeln(image);
            final caption = block.caption?.trim();
            if (caption != null && caption.isNotEmpty) {
              buffer.writeln();
              buffer.writeln('*$caption*');
            }
            buffer.writeln();
          }
        case MediaBlock():
          final media = _media(block);
          if (media.isNotEmpty) {
            buffer.writeln(media);
            buffer.writeln();
          }
        case PageBreakBlock():
          buffer.writeln();
          buffer.writeln('---');
          buffer.writeln();
        case FootnoteBlock():
          notes.add('[^${block.number}]: ${_inline(block.runs)}');
      }
    }
    if (notes.isNotEmpty) {
      buffer.writeln();
      for (final note in notes) {
        buffer.writeln(note);
      }
    }
    return buffer.toString().trimRight() + '\n';
  }

  static String _media(MediaBlock block) {
    if (block.data.isEmpty) return '';
    final mime = block.mimeType.isEmpty
        ? (block.kind == MediaKind.audio ? 'audio/mpeg' : 'video/mp4')
        : block.mimeType;
    return '[${block.description}](data:$mime;base64,${base64Encode(block.data)})';
  }

  static String _image(ImageBlock block) {
    if (block.data.isEmpty) return '';
    final mime = block.mimeType.isEmpty ? 'image/png' : block.mimeType;
    final alt = block.alt.trim().isEmpty ? '图片' : block.alt.trim();
    return '![$alt](data:$mime;base64,${base64Encode(block.data)})';
  }

  static String _table(TableBlock table) {
    if (table.rows.isEmpty) return '';
    final columns =
        table.rows.fold<int>(0, (max, row) => row.length > max ? row.length : max);
    if (columns == 0) return '';

    List<String> normalizeRow(List<String> row, {bool header = false}) {
      final cells = List<String>.generate(columns, (i) => i < row.length ? row[i] : '');
      return cells
          .map((cell) => cell
              .replaceAll('|', '\\|')
              .replaceAll('\n', '<br>')
              .trim())
          .toList();
    }

    final buffer = StringBuffer();
    final hasHeader = table.headerRow && table.rows.isNotEmpty;
    final header = hasHeader
        ? normalizeRow(table.rows.first, header: true)
        : List<String>.generate(columns, (i) => '列${i + 1}');
    buffer.writeln('| ${header.join(' | ')} |');
    buffer.writeln('| ${List<String>.filled(columns, '---').join(' | ')} |');

    final start = hasHeader ? 1 : 0;
    for (var r = start; r < table.rows.length; r++) {
      buffer.writeln('| ${normalizeRow(table.rows[r]).join(' | ')} |');
    }
    return buffer.toString().trimRight();
  }

  static String _inline(List<InlineRun> runs) {
    final buffer = StringBuffer();
    for (final run in runs) {
      final ref = run.footnoteRef;
      if (ref != null) {
        buffer.write('[^$ref]');
        continue;
      }
      var text = run.text;
      if (run.code) {
        text = '`$text`';
      } else {
        text = text
            .replaceAll('\\', '\\\\')
            .replaceAll('*', '\\*')
            .replaceAll('_', '\\_')
            .replaceAll('`', '\\`');
        if (run.italic) text = '*$text*';
        if (run.bold) text = '**$text**';
      }
      if (run.underline) text = '<u>$text</u>';
      if (run.strike) text = '~~$text~~';
      if (run.superscript) text = '<sup>$text</sup>';
      if (run.subscript) text = '<sub>$text</sub>';
      buffer.write(text);
    }
    return buffer.toString();
  }
}
