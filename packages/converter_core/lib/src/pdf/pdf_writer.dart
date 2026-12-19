import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../models.dart';

enum PdfPageSize { a4, letter }

/// 使用纯 Dart PDF 引擎生成文档。
///
/// 中文字体以 TTF 字节传入（应用内打包开源字体），PDF 库会按实际用到的
/// 字符做子集化，避免把整套中文字体塞进每个 PDF。
class PdfWriter {
  static Future<Uint8List> writeDoc(
    DocModel model, {
    required Uint8List fontBytes,
    Uint8List? boldFontBytes,
    PdfPageSize pageSize = PdfPageSize.a4,
  }) async {
    final fonts = _PdfFontSet(fontBytes, boldFontBytes);
    final document = pw.Document(
      title: model.title.isEmpty ? 'Astra Universal Converter' : model.title,
      author: 'Astra Universal Converter',
      creator: 'Astra Universal Converter',
    );

    final blocks = model.blocks.isEmpty
        ? <DocBlock>[
            const ParagraphBlock([InlineRun('（文档没有可输出的文字内容）')]),
          ]
        : model.blocks;

    document.addPage(
      pw.MultiPage(
        pageFormat: _format(pageSize),
        maxPages: 5000,
        theme: fonts.theme,
        margin: const pw.EdgeInsets.fromLTRB(48, 52, 48, 52),
        footer: (context) => _footer(context, fonts),
        build: (context) => [
          for (final block in blocks) _docBlock(block, fonts),
        ],
      ),
    );
    return document.save();
  }

  static Future<Uint8List> writeWorkbook(
    WorkbookModel workbook, {
    required Uint8List fontBytes,
    Uint8List? boldFontBytes,
    PdfPageSize pageSize = PdfPageSize.a4,
  }) async {
    final fonts = _PdfFontSet(fontBytes, boldFontBytes);
    final document = pw.Document(
      title: '表格导出',
      author: 'Astra Universal Converter',
      creator: 'Astra Universal Converter',
    );

    final maxColumns = workbook.sheets.fold<int>(
      0,
      (max, sheet) => sheet.maxColumns > max ? sheet.maxColumns : max,
    );
    final landscape = maxColumns > 6;
    final format = _format(pageSize);

    document.addPage(
      pw.MultiPage(
        pageFormat: landscape ? format.landscape : format,
        maxPages: 5000,
        theme: fonts.theme,
        margin: const pw.EdgeInsets.fromLTRB(36, 44, 36, 44),
        footer: (context) => _footer(context, fonts),
        build: (context) => [
          for (var i = 0; i < workbook.sheets.length; i++) ...[
            if (i > 0) pw.SizedBox(height: 18),
            pw.Text(
              workbook.sheets[i].name,
              style: fonts.style(fontSize: 14, bold: true),
              lineSplitter: cjkLineSplitter,
            ),
            pw.SizedBox(height: 8),
            if (workbook.sheets[i].rows.isEmpty)
              pw.Text('（空工作表）', style: fonts.style(fontSize: 10),
                  lineSplitter: cjkLineSplitter)
            else
              _table(workbook.sheets[i].rows, fonts),
          ],
        ],
      ),
    );
    return document.save();
  }

  static PdfPageFormat _format(PdfPageSize size) {
    return size == PdfPageSize.letter ? PdfPageFormat.letter : PdfPageFormat.a4;
  }

  static pw.Widget _footer(pw.Context context, _PdfFontSet fonts) {
    return pw.Container(
      alignment: pw.Alignment.centerRight,
      margin: const pw.EdgeInsets.only(top: 12),
      child: pw.Text(
        '第 ${context.pageNumber} 页 / 共 ${context.pagesCount} 页',
        style: fonts.style(fontSize: 8, color: PdfColors.grey600),
        lineSplitter: cjkLineSplitter,
      ),
    );
  }

  static pw.Widget _docBlock(DocBlock block, _PdfFontSet fonts) {
    switch (block) {
      case HeadingBlock():
        final sizes = {1: 21.0, 2: 17.0, 3: 14.5, 4: 13.0, 5: 12.0, 6: 11.5};
        return pw.Padding(
          padding: pw.EdgeInsets.only(top: block.level <= 2 ? 12 : 8, bottom: 6),
          child: _richText(
            block.runs,
            fonts,
            style: fonts.style(
              fontSize: sizes[block.level.clamp(1, 6)] ?? 12,
              bold: true,
              color: PdfColors.grey900,
            ),
          ),
        );
      case ParagraphBlock():
        if (block.runs.every((run) => run.text.trim().isEmpty)) {
          return pw.SizedBox(height: 6);
        }
        final content = _richText(block.runs, fonts, style: fonts.style(fontSize: 10.5));
        if (block.quote) {
          return pw.Container(
            margin: const pw.EdgeInsets.symmetric(vertical: 4),
            padding: const pw.EdgeInsets.only(left: 10),
            decoration: const pw.BoxDecoration(
              border: pw.Border(
                left: pw.BorderSide(color: PdfColors.grey400, width: 2),
              ),
            ),
            child: content,
          );
        }
        return pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 7),
          child: content,
        );
      case ListBlock():
        return pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 6),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < block.items.length; i++)
                pw.Padding(
                  padding: const pw.EdgeInsets.only(left: 8, bottom: 2),
                  child: _richText(
                    [InlineRun(block.ordered ? '${i + 1}. ' : '• '), ...block.items[i]],
                    fonts,
                    style: fonts.style(fontSize: 10.5),
                  ),
                ),
            ],
          ),
        );
      case TableBlock():
        return pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 6),
          child: _table(block.rows, fonts, headerRow: block.headerRow),
        );
      case CodeBlock():
        return pw.Container(
          width: double.infinity,
          margin: const pw.EdgeInsets.symmetric(vertical: 6),
          padding: const pw.EdgeInsets.all(10),
          decoration: pw.BoxDecoration(
            color: PdfColors.grey100,
            borderRadius: pw.BorderRadius.circular(4),
          ),
          child: pw.Text(
            block.text,
            style: fonts.style(fontSize: 8.8, color: PdfColors.grey900),
            lineSplitter: cjkLineSplitter,
          ),
        );
      case ImageBlock():
        if (block.data.isEmpty) {
          return pw.SizedBox(height: 4);
        }
        try {
          final image = pw.MemoryImage(block.data);
          return pw.Padding(
            padding: const pw.EdgeInsets.symmetric(vertical: 6),
            child: pw.Center(
              child: pw.ConstrainedBox(
                constraints: const pw.BoxConstraints(maxWidth: 460, maxHeight: 520),
                child: pw.Image(image, fit: pw.BoxFit.contain),
              ),
            ),
          );
        } catch (_) {
          return pw.Padding(
            padding: const pw.EdgeInsets.symmetric(vertical: 4),
            child: pw.Text(
              '[图片：${block.description}]',
              style: fonts.style(fontSize: 9.5, color: PdfColors.grey600),
              lineSplitter: cjkLineSplitter,
            ),
          );
        }
      case PageBreakBlock():
        return pw.NewPage();
      case MediaBlock():
        return pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 4),
          child: pw.Text(
            '[${block.description}]',
            style: fonts.style(fontSize: 9.5, color: PdfColors.grey600),
            lineSplitter: cjkLineSplitter,
          ),
        );
      case FootnoteBlock():
        return pw.Padding(
          padding: const pw.EdgeInsets.only(left: 12, top: 2),
          child: _richText(
            [InlineRun('${block.number}. ', bold: true), ...block.runs],
            fonts,
            style: fonts.style(fontSize: 8.8, color: PdfColors.grey700),
          ),
        );
    }
  }

  static pw.Widget _table(
    List<List<String>> rows,
    _PdfFontSet fonts, {
    bool headerRow = true,
  }) {
    final columns =
        rows.fold<int>(0, (max, row) => row.length > max ? row.length : max);
    if (columns == 0) return pw.SizedBox();

    return pw.Table(
      border: pw.TableBorder.all(color: PdfColors.grey400, width: .4),
      columnWidths: {
        for (var i = 0; i < columns; i++) i: const pw.FlexColumnWidth(1),
      },
      children: [
        for (var r = 0; r < rows.length; r++)
          pw.TableRow(
            repeat: headerRow && r == 0,
            decoration: headerRow && r == 0
                ? const pw.BoxDecoration(color: PdfColors.grey200)
                : null,
            children: [
              for (var c = 0; c < columns; c++)
                pw.Padding(
                  padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
                  child: _richText(
                    [InlineRun(c < rows[r].length ? rows[r][c] : '',
                        bold: headerRow && r == 0)],
                    fonts,
                    style: fonts.style(fontSize: 9),
                  ),
                ),
            ],
          ),
      ],
    );
  }

  static pw.Widget _richText(
    List<InlineRun> runs,
    _PdfFontSet fonts, {
    required pw.TextStyle style,
  }) {
    return pw.RichText(
      text: pw.TextSpan(
        style: style,
        children: [
          for (final run in runs)
            pw.TextSpan(
              text: run.text,
              style: style.copyWith(
                fontWeight: run.bold ? pw.FontWeight.bold : null,
                fontStyle: run.italic ? pw.FontStyle.italic : null,
                color: run.color != null
                    ? PdfColor.fromInt(run.color!)
                    : (run.code ? PdfColors.blueGrey800 : null),
                decoration: _decoration(run),
                fontSize: run.superscript || run.subscript
                    ? (run.fontSize ?? style.fontSize ?? 10.5) * 0.72
                    : run.fontSize,
              ),
            ),
        ],
      ),
      lineSplitter: cjkLineSplitter,
    );
  }

  static pw.TextDecoration? _decoration(InlineRun run) {
    if (run.underline && run.strike) {
      return pw.TextDecoration.combine(
        [pw.TextDecoration.underline, pw.TextDecoration.lineThrough],
      );
    }
    if (run.underline) return pw.TextDecoration.underline;
    if (run.strike) return pw.TextDecoration.lineThrough;
    return null;
  }
}

class _PdfFontSet {
  _PdfFontSet(Uint8List regular, Uint8List? bold)
      : base = pw.Font.ttf(ByteData.sublistView(regular)),
        boldFont = bold == null ? null : pw.Font.ttf(ByteData.sublistView(bold));

  final pw.Font base;
  final pw.Font? boldFont;

  pw.ThemeData get theme => pw.ThemeData.withFont(
        base: base,
        bold: boldFont ?? base,
        italic: base,
        boldItalic: boldFont ?? base,
      );

  pw.TextStyle style({
    double fontSize = 10.5,
    bool bold = false,
    PdfColor? color,
  }) {
    return pw.TextStyle(
      fontSize: fontSize,
      fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
      color: color,
      wordSpacing: 0,
      lineSpacing: 3,
    );
  }
}

/// 支持中文按字断行，同时保留西文单词完整性与空格宽度。
List<String> cjkLineSplitter(String line) {
  final tokens = <String>[];
  final buffer = StringBuffer();

  void flush() {
    if (buffer.isNotEmpty) {
      tokens.add(buffer.toString());
      buffer.clear();
    }
  }

  for (final rune in line.runes) {
    final char = String.fromCharCode(rune);
    if (char.trim().isEmpty) {
      flush();
      tokens.add(' ');
      continue;
    }
    if (_isCjk(rune)) {
      flush();
      if (_isClosingPunctuation(rune) && tokens.isNotEmpty && tokens.last != ' ') {
        tokens[tokens.length - 1] = tokens.last + char;
      } else {
        tokens.add(char);
      }
      continue;
    }
    buffer.write(char);
  }
  flush();
  return tokens;
}

bool _isCjk(int rune) {
  return (rune >= 0x2E80 && rune <= 0x9FFF) ||
      (rune >= 0xAC00 && rune <= 0xD7AF) ||
      (rune >= 0xF900 && rune <= 0xFAFF) ||
      (rune >= 0xFE30 && rune <= 0xFE4F) ||
      (rune >= 0xFF00 && rune <= 0xFFEF) ||
      (rune >= 0x20000 && rune <= 0x2FA1F);
}

bool _isClosingPunctuation(int rune) {
  const closings = {
    0x3001, 0x3002, 0x3005, 0x3009, 0x300B, 0x300D, 0x300F, 0x3011,
    0x3015, 0x3017, 0x3019, 0x301B, 0x301E, 0x301F, 0xFF01, 0xFF09,
    0xFF0C, 0xFF0E, 0xFF1A, 0xFF1B, 0xFF1F, 0xFF3D, 0xFF5D, 0xFF60,
  };
  return closings.contains(rune) || rune == 0x2026 || rune == 0x201D || rune == 0x2019;
}
