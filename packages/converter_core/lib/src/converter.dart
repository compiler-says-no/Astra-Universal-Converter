import 'dart:convert';
import 'dart:typed_data';

import 'internal/csv.dart';
import 'internal/text_codec.dart';
import 'docx/docx_reader.dart';
import 'docx/docx_writer.dart';
import 'epub/epub_reader.dart';
import 'epub/epub_writer.dart';
import 'formats.dart';
import 'html/html_reader.dart';
import 'image/image_converter.dart';
import 'markdown/markdown_reader.dart';
import 'models.dart';
import 'pdf/image_to_pdf.dart';
import 'pdf/pdf_layout_reader.dart';
import 'pdf/pdf_text_extractor.dart';
import 'pdf/pdf_writer.dart';
import 'pptx/pptx_reader.dart';
import 'pptx/pptx_writer.dart';
import 'subtitle/subtitle_codec.dart';
import 'writers/html_writer.dart';
import 'writers/markdown_writer.dart';
import 'writers/text_writer.dart';
import 'xlsx/xlsx_reader.dart';
import 'xlsx/xlsx_writer.dart';

class ConversionOptions {
  const ConversionOptions({
    this.pdfPageSize = PdfPageSize.a4,
    this.sheetIndex = 0,
    this.includeAllSheets = true,
    this.imageQuality = 88,
    this.imageMaxDimension = 0,
  });

  final PdfPageSize pdfPageSize;

  /// 导出 CSV 时使用的工作表下标。
  final int sheetIndex;

  /// 导出 HTML/PDF/TXT 时是否包含全部工作表。
  final bool includeAllSheets;

  /// 图片转 JPEG/WebP 时的质量，1–100。
  final int imageQuality;

  /// 图片长边上限（像素）；0 表示保持原尺寸。
  final int imageMaxDimension;
}

class ConversionResult {
  ConversionResult({
    required this.bytes,
    required this.suggestedFileName,
    List<String>? warnings,
  }) : warnings = warnings ?? const [];

  final Uint8List bytes;
  final String suggestedFileName;
  final List<String> warnings;
}

class ConversionException implements Exception {
  ConversionException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 转换阶段进度回调。[fraction] 为 0–1 的粗粒度进度。
typedef ConversionProgress = void Function(String stage, double fraction);

class Converter {
  /// 执行一次本地转换。整个过程无网络请求，也不依赖系统 Office。
  static Future<ConversionResult> convert({
    required Uint8List input,
    required FileFormat source,
    required FileFormat target,
    required String sourceFileName,
    Uint8List? pdfFontBytes,
    Uint8List? pdfBoldFontBytes,
    ConversionOptions options = const ConversionOptions(),
    ConversionProgress? onProgress,
  }) async {
    void report(String stage, double fraction) =>
        onProgress?.call(stage, fraction);
    if (source == target) {
      throw ConversionException('源格式与目标格式相同：${source.label}');
    }
    if (!source.canConvertTo(target)) {
      throw ConversionException(
        '${source.label} 暂不支持转换为 ${target.label}。'
        '请查看「能力说明」了解支持范围与替代做法。',
      );
    }

    final warnings = <String>[];
    final baseName = _baseName(sourceFileName);
    DocModel? document;
    WorkbookModel? workbook;

    if (source.isImage || target.isImage) {
      report('正在转换图片…', 0.3);
      final result =
          await _convertImage(input, source, target, baseName, options);
      report('完成', 1);
      return result;
    }
    if (source.isSubtitle) {
      report('正在转换字幕…', 0.3);
      final result =
          _convertSubtitle(input, source, target, baseName, warnings);
      report('完成', 1);
      return result;
    }

    report('正在解析文件…', 0.1);

    try {
      switch (source) {
        case FileFormat.txt:
          final decoded = decodeTextBytes(input);
          _noteEncoding(decoded, warnings);
          document = _textToDoc(decoded.text, baseName);
        case FileFormat.md:
          final decoded = decodeTextBytes(input);
          _noteEncoding(decoded, warnings);
          document = MarkdownReader.read(decoded.text);
        case FileFormat.html:
          document = HtmlReader.read(input);
          warnings.add('HTML 中的脚本不会执行也不会保留；相对路径的图片与音视频无法读取，内嵌 data URI 可用。');
        case FileFormat.csv:
          final decoded = decodeTextBytes(input);
          _noteEncoding(decoded, warnings);
          final rows = parseCsv(decoded.text);
          final sheetName = _sanitizeSheetName(baseName);
          workbook = WorkbookModel([SheetModel(sheetName, rows)]);
        case FileFormat.xlsx:
          workbook = XlsxReader.read(input);
          warnings.add('公式使用文件内缓存的计算结果；图片、图表等对象未包含。');
        case FileFormat.docx:
          document = DocxReader.read(input);
        case FileFormat.pptx:
          document = PptxReader.read(input);
        case FileFormat.pdf:
          final pages = PdfTextExtractor.extractLayout(input);
          final hasText = pages
              .any((page) => page.lines.any((line) => line.text.trim().isNotEmpty));
          if (!hasText) {
            throw ConversionException(
              '没有从 PDF 中提取到文字。它可能是扫描件或受保护的文档；'
              '请到「音视频 / OCR」页对图片或 PDF 做本地文字识别。',
            );
          }
          if (target == FileFormat.txt) {
            document = _textToDoc(PdfTextExtractor.extract(input), baseName);
            warnings.add('PDF 仅提取文字，不保留版面和图片。');
          } else {
            document = PdfLayoutReader.read(pages, baseName);
            warnings.add(
              'PDF 版面按文字位置与字号近似重建：保留段落顺序、标题层级与分页；'
              '表格线、图片与精确排版未还原。',
            );
          }
        case FileFormat.epub:
          document = EpubReader.read(input);
          warnings.add('EPUB 的图片、封面、脚注与常用排版样式会尽量保留；脚本只检测不执行，受 DRM 保护的文件会被拒绝。');
        case FileFormat.png ||
            FileFormat.jpg ||
            FileFormat.gif ||
            FileFormat.webp ||
            FileFormat.heic ||
            FileFormat.avif ||
            FileFormat.srt ||
            FileFormat.vtt ||
            FileFormat.ass:
          throw ConversionException('内部错误：图片与字幕应走独立转换流程。');
      }
    } on ConversionException {
      rethrow;
    } on FormatException catch (error) {
      throw ConversionException('文件解析失败：${error.message}');
    } catch (error) {
      throw ConversionException('文件解析失败：$error');
    }

    if (document != null) {
      document = _ensureTitle(document, baseName);
      for (final notice in document.notices) {
        if (!warnings.contains(notice)) warnings.add(notice);
      }
      if (document.blocks.any((block) => block is MediaBlock) &&
          target != FileFormat.epub &&
          target != FileFormat.html &&
          target != FileFormat.md) {
        warnings.add('音频/视频只在 EPUB、HTML、Markdown 中保留，当前格式以占位文字代替。');
      }
      if (source == FileFormat.docx && target != FileFormat.docx) {
        warnings.add('文档中的图表、文本框、批注等复杂对象未包含在转换结果中。');
      }
      if (source == FileFormat.pptx && target != FileFormat.docx) {
        warnings.add('演示文稿中的图片、图表等嵌入对象未包含在转换结果中。');
      }
      if (target == FileFormat.pdf &&
          (source == FileFormat.docx || source == FileFormat.pptx)) {
        warnings.add('PDF 为文本重排结果，分页和排版可能与原文件不同。');
      }
    }

    report('正在生成${target.label}…', 0.6);

    if (workbook != null && source == FileFormat.xlsx) {
      if (target == FileFormat.csv && workbook.sheets.length > 1) {
        final index = options.sheetIndex.clamp(0, workbook.sheets.length - 1);
        warnings.add('CSV 一次只能保存一个工作表，已导出「${workbook.sheets[index].name}」。');
      }
    }

    if (target == FileFormat.pptx) {
      warnings.add(
        'PPTX 为文本与表格的重新排版结果：按标题分页，图片、图表、动画、'
        '母版和原文件精确版面不会保留。',
      );
    }
    if (target == FileFormat.csv && workbook == null) {
      warnings.add('纯文本按行导出为单列 CSV；如需多列，请先将文件另存为 .csv 再转换。');
    }

    Uint8List output;
    try {
      switch (target) {
        case FileFormat.txt:
          output = utf8.encode(
            TextWriter.write(document ?? _workbookToDoc(workbook!, options)),
          );
        case FileFormat.md:
          output = utf8.encode(MarkdownWriter.write(document!));
        case FileFormat.html:
          output = utf8.encode(
            HtmlWriter.write(document ?? _workbookToDoc(workbook!, options)),
          );
        case FileFormat.docx:
          output = DocxWriter.write(
            document ?? _workbookToDoc(workbook!, options),
          );
        case FileFormat.xlsx:
          output = XlsxWriter.write(workbook!);
        case FileFormat.csv:
          final csvSheet = workbook != null
              ? workbook.sheets[
                  options.sheetIndex.clamp(0, workbook.sheets.length - 1)]
              : _documentToSheet(document!);
          final csvText = writeCsv(csvSheet.rows);
          // 带 BOM 的 UTF-8，避免 Windows Excel 打开中文乱码。
          output = utf8.encode('\uFEFF$csvText');
        case FileFormat.pdf:
          if (pdfFontBytes == null) {
            throw ConversionException('缺少内置中文字体，无法生成 PDF。');
          }
          output = workbook != null
              ? await PdfWriter.writeWorkbook(
                  workbook,
                  fontBytes: pdfFontBytes,
                  boldFontBytes: pdfBoldFontBytes,
                  pageSize: options.pdfPageSize,
                )
              : await PdfWriter.writeDoc(
                  document!,
                  fontBytes: pdfFontBytes,
                  boldFontBytes: pdfBoldFontBytes,
                  pageSize: options.pdfPageSize,
                );
        case FileFormat.pptx:
          output = PptxWriter.write(
            document ?? _workbookToDoc(workbook!, options),
          );
        case FileFormat.epub:
          output = EpubWriter.write(document!);
        case FileFormat.png ||
            FileFormat.jpg ||
            FileFormat.gif ||
            FileFormat.webp ||
            FileFormat.heic ||
            FileFormat.avif ||
            FileFormat.srt ||
            FileFormat.vtt ||
            FileFormat.ass:
          throw ConversionException('内部错误：图片与字幕应走独立转换流程。');
      }
    } on ConversionException {
      rethrow;
    } catch (error) {
      throw ConversionException('生成 ${target.label} 失败：$error');
    }

    report('完成', 1);
    return ConversionResult(
      bytes: output,
      suggestedFileName: '$baseName.${target.extension}',
      warnings: warnings,
    );
  }

  static Future<ConversionResult> _convertImage(
    Uint8List input,
    FileFormat source,
    FileFormat target,
    String baseName,
    ConversionOptions options,
  ) async {
    final warnings = <String>[];
    if (source == FileFormat.heic || source == FileFormat.avif) {
      throw ConversionException(
        '${source.label} 需要系统级编解码支持，请通过应用界面转换；'
        '纯 Dart 内核不内置 HEIC/AVIF 解码器。',
      );
    }
    if (source == FileFormat.gif) {
      warnings.add('GIF 动图只保留第一帧，动画不会被保留。');
    }
    if (target == FileFormat.pdf) {
      try {
        final output = await ImageToPdf.convert(
          [input],
          pageSize: options.pdfPageSize,
        );
        return ConversionResult(
          bytes: output,
          suggestedFileName: '$baseName.pdf',
          warnings: warnings,
        );
      } on FormatException catch (error) {
        throw ConversionException(error.message);
      }
    }
    if (target == FileFormat.jpg) {
      warnings.add('JPEG 不支持透明通道，透明区域已合成到白色背景。');
    }
    try {
      final output = ImageConverter.convert(
        input,
        target,
        quality: options.imageQuality,
        maxDimension: options.imageMaxDimension,
      );
      return ConversionResult(
        bytes: output,
        suggestedFileName: '$baseName.${target.extension}',
        warnings: warnings,
      );
    } on FormatException catch (error) {
      throw ConversionException(error.message);
    }
  }

  static ConversionResult _convertSubtitle(
    Uint8List input,
    FileFormat source,
    FileFormat target,
    String baseName,
    List<String> warnings,
  ) {
    final decoded = decodeTextBytes(input);
    _noteEncoding(decoded, warnings);
    try {
      final document = SubtitleCodec.parse(decoded.text, source);
      if (document.cues.isEmpty) {
        throw ConversionException('字幕中没有解析到有效的时间轴与台词。');
      }
      final String text;
      if (target == FileFormat.txt) {
        text = SubtitleCodec.toPlainText(document);
      } else {
        text = SubtitleCodec.write(document, target);
        if (source == FileFormat.ass || target == FileFormat.ass) {
          warnings.add('ASS 的字体、颜色、位置等样式与特效不会保留。');
        }
      }
      return ConversionResult(
        bytes: Uint8List.fromList(utf8.encode(text)),
        suggestedFileName: '$baseName.${target.extension}',
        warnings: warnings,
      );
    } on ConversionException {
      rethrow;
    } on FormatException catch (error) {
      throw ConversionException(error.message);
    }
  }

  static DocModel _ensureTitle(DocModel model, String title) {
    if (model.title.isNotEmpty) return model;
    return DocModel(title: title, blocks: model.blocks, notices: model.notices);
  }

  static void _noteEncoding(DecodedText decoded, List<String> warnings) {
    if (decoded.encoding != 'UTF-8') {
      warnings.add('检测到 ${decoded.encoding} 编码，已自动解码。');
    }
  }

  /// 纯文本按空行分段，段内单换行保留为硬换行。
  static DocModel _textToDoc(String text, String title) {
    final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final lines = normalized.split('\n');
    final blocks = <DocBlock>[];
    final buffer = <String>[];

    void flush() {
      if (buffer.isEmpty) return;
      final runs = <InlineRun>[];
      for (var i = 0; i < buffer.length; i++) {
        if (i > 0) runs.add(const InlineRun('\n'));
        runs.add(InlineRun(buffer[i]));
      }
      blocks.add(ParagraphBlock(runs));
      buffer.clear();
    }

    for (final line in lines) {
      if (line.trim().isEmpty) {
        flush();
        continue;
      }
      buffer.add(line);
    }
    flush();

    return DocModel(title: title, blocks: blocks);
  }

  static DocModel _workbookToDoc(
    WorkbookModel workbook,
    ConversionOptions options,
  ) {
    final blocks = <DocBlock>[];
    final sheets = options.includeAllSheets
        ? workbook.sheets
        : [
            workbook.sheets[options.sheetIndex.clamp(
              0,
              workbook.sheets.length - 1,
            )],
          ];

    for (var i = 0; i < sheets.length; i++) {
      final sheet = sheets[i];
      if (sheets.length > 1) {
        blocks.add(HeadingBlock(2, [InlineRun(sheet.name)]));
      }
      if (sheet.rows.isEmpty) {
        blocks.add(const ParagraphBlock([InlineRun('（空工作表）')]));
      } else {
        blocks.add(TableBlock(sheet.rows));
      }
      if (i < sheets.length - 1) {
        blocks.add(const ParagraphBlock([InlineRun('')]));
      }
    }
    return DocModel(blocks: blocks);
  }

  static SheetModel _documentToSheet(DocModel document) {
    final text = TextWriter.write(document);
    final rows = <List<String>>[
      for (final line in text.split('\n'))
        if (line.trim().isNotEmpty) [line],
    ];
    return SheetModel(
      _sanitizeSheetName(document.title),
      rows.isEmpty ? [<String>['']] : rows,
    );
  }

  static String _baseName(String fileName) {
    var name = fileName.replaceAll('\\', '/');
    final slash = name.lastIndexOf('/');
    if (slash >= 0) name = name.substring(slash + 1);
    final dot = name.lastIndexOf('.');
    if (dot > 0) name = name.substring(0, dot);
    name = name.trim();
    return name.isEmpty ? '转换结果' : name;
  }

  static String _sanitizeSheetName(String name) {
    var value = name.replaceAll(RegExp(r'[\[\]:*?/\\]'), '_').trim();
    if (value.isEmpty) value = 'Sheet1';
    return value.length > 31 ? value.substring(0, 31) : value;
  }
}
