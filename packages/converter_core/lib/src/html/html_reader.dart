import 'dart:convert';
import 'dart:typed_data';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

import '../internal/text_codec.dart';
import '../models.dart';
import 'simple_css.dart';

/// 图片、样式表等外部资源的读取回调。
///
/// EPUB 会传入基于压缩包路径的解析器；独立 HTML 没有文件上下文时传 null，
/// 此时仅内嵌 data URI 图片可用。
typedef HtmlResourceResolver = HtmlResource? Function(String href);

class HtmlResource {
  const HtmlResource(this.bytes, {this.mimeType});

  final Uint8List bytes;
  final String? mimeType;
}

/// 读取 HTML / XHTML：解析语义标签、常用 CSS 样式、内嵌图片与音视频，
/// 并把脚注引用转换为上标编号 + 文末注。
class HtmlReader {
  static DocModel read(
    Uint8List bytes, {
    HtmlResourceResolver? resources,
    List<String>? notices,
  }) {
    final collected = notices ?? <String>[];
    final decoded = decodeTextBytes(bytes);
    final document = html_parser.parse(decoded.text);
    final title = document.head?.querySelector('title')?.text.trim() ?? '';
    final sheets = _StyleSheets.load(document, resources);
    final footnotes = _Footnotes.collect(document);
    final root = document.body ?? document.documentElement;
    final blocks = <DocBlock>[];
    _reportScripts(document, collected);
    if (root != null) {
      _readBlocks(
        root,
        blocks,
        _ReadContext(
          sheets: sheets,
          resources: resources,
          footnotes: footnotes,
          notices: collected,
        ),
      );
    }
    if (footnotes.hasNotes) {
      for (final note in footnotes.readNotes(sheets, resources, collected)) {
        blocks.add(FootnoteBlock(note.number, note.runs));
      }
      _addNotice(
        collected,
        '识别到 ${footnotes.count} 条脚注，已转为上标引用与文末注。',
      );
    }
    return DocModel(title: title, blocks: blocks, notices: collected);
  }

  static void _reportScripts(dom.Document document, List<String> notices) {
    final scripts = document.querySelectorAll('script');
    if (scripts.isEmpty) return;
    final external = scripts
        .where((script) => (script.attributes['src'] ?? '').trim().isNotEmpty)
        .length;
    final inline = scripts.length - external;
    final parts = <String>[
      if (inline > 0) '内联 $inline 个',
      if (external > 0) '外链 $external 个',
    ];
    _addNotice(
      notices,
      '检测到 ${scripts.length} 个脚本（${parts.join('，')}）：出于安全考虑不会执行，'
      '也不会写入转换结果。',
    );
  }

  static void _addNotice(List<String> notices, String message) {
    if (!notices.contains(message)) notices.add(message);
  }

  static void _readBlocks(
    dom.Node node,
    List<DocBlock> output,
    _ReadContext context,
  ) {
    for (final child in node.nodes) {
      if (child is dom.Text) {
        final text = _normalizeWhitespace(child.text).trim();
        if (text.isNotEmpty) {
          output.add(ParagraphBlock(
            [_styledRun(text, context.inline)],
            quote: context.quote,
            align: context.align,
            indent: context.indent,
          ));
        }
        continue;
      }
      if (child is! dom.Element) continue;

      final tag = child.localName?.toLowerCase() ?? '';
      if (_hiddenTags.contains(tag)) continue;
      if (context.footnotes?.isNoteElement(child) == true) continue;

      final declarations = context.sheets.declarationsFor(child);
      if (_isHidden(declarations)) continue;

      final style = context.inline.apply(declarations);
      final align = _textAlign(declarations) ?? context.align;
      final indent = _textIndent(declarations) ?? context.indent;
      final next = _ReadContext(
        sheets: context.sheets,
        resources: context.resources,
        inline: style,
        align: align,
        indent: indent,
        quote: context.quote,
        footnotes: context.footnotes,
        notices: context.notices,
      );

      switch (tag) {
        case 'script' || 'style' || 'noscript' || 'template' || 'head':
          break;
        case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
          final content = _inlineContent(child, next);
          final level = int.parse(tag.substring(1));
          if (content.runs.isNotEmpty) {
            output.add(HeadingBlock(level, content.runs, align: align));
          }
          _appendContent(output, content);
        case 'p':
          final content = _inlineContent(child, next);
          if (content.runs.isNotEmpty) {
            output.add(ParagraphBlock(
              content.runs,
              quote: context.quote,
              align: align,
              indent: indent,
            ));
          }
          _appendContent(output, content);
        case 'div' ||
              'section' ||
              'article' ||
              'main' ||
              'body' ||
              'header' ||
              'footer' ||
              'aside' ||
              'nav' ||
              'center':
          _readBlocks(child, output, next);
        case 'ul' || 'ol':
          final items = <List<InlineRun>>[];
          final extras = <DocBlock>[];
          for (final li in child.children.where((e) => e.localName == 'li')) {
            if (context.footnotes?.isNoteElement(li) == true) continue;
            final liContext = next.copyWith(
              style: next.inline.apply(context.sheets.declarationsFor(li)),
            );
            final content = _inlineContent(li, liContext);
            if (content.runs.isNotEmpty) items.add(content.runs);
            extras.addAll(content.images);
            extras.addAll(content.media);
          }
          if (items.isNotEmpty) {
            output.add(ListBlock(ordered: tag == 'ol', items: items));
          }
          output.addAll(extras);
        case 'table':
          final table = _readTable(child);
          if (table != null) output.add(table);
        case 'pre':
          final text = child.text.replaceAll('\r\n', '\n').trimRight();
          if (text.trim().isNotEmpty) output.add(CodeBlock(text));
        case 'blockquote':
          _readBlocks(child, output, next.copyWith(quote: true));
        case 'figure':
          _readFigure(child, output, next);
        case 'audio' || 'video':
          final media = _mediaFrom(child, context);
          if (media != null) output.add(media);
        case 'img':
          final image = _imageFrom(child, context.resources);
          if (image != null) output.add(image);
        case 'svg':
          final image = _svgImage(child, context.resources);
          if (image != null) output.add(image);
        case 'br' || 'hr':
          break;
        default:
          // span/a 等行内元素在块级位置出现时，按段落读取其文字与图片。
          final content = _inlineContent(child, next);
          if (content.runs.isNotEmpty) {
            output.add(ParagraphBlock(
              content.runs,
              quote: context.quote,
              align: align,
              indent: indent,
            ));
          }
          _appendContent(output, content);
      }
    }
  }

  static void _appendContent(List<DocBlock> output, _InlineContent content) {
    output.addAll(content.images);
    output.addAll(content.media);
  }

  static void _readFigure(
    dom.Element figure,
    List<DocBlock> output,
    _ReadContext context,
  ) {
    final images = <ImageBlock>[];
    for (final element in figure.querySelectorAll('img, svg')) {
      final tag = element.localName?.toLowerCase();
      final image = tag == 'img'
          ? _imageFrom(element, context.resources)
          : _svgImage(element, context.resources);
      if (image != null) images.add(image);
    }
    final caption = figure.querySelector('figcaption')?.text.trim();
    if (images.isNotEmpty) {
      if (caption != null && caption.isNotEmpty) {
        images[images.length - 1] = ImageBlock(
          images.last.data,
          mimeType: images.last.mimeType,
          alt: images.last.alt,
          caption: caption,
          width: images.last.width,
        );
      }
      output.addAll(images);
      return;
    }
    _readBlocks(figure, output, context);
  }

  static _InlineContent _inlineContent(dom.Node node, _ReadContext context) {
    final content = _InlineContent();
    _collectInline(node, content, context.inline, context);
    _mergeRuns(content.runs);
    return content;
  }

  static void _collectInline(
    dom.Node node,
    _InlineContent content,
    _InlineStyle style,
    _ReadContext context,
  ) {
    for (final child in node.nodes) {
      if (child is dom.Text) {
        final text = _normalizeWhitespace(child.text);
        if (text.isNotEmpty) {
          content.runs.add(_styledRun(text, style));
        }
        continue;
      }
      if (child is! dom.Element) continue;

      final tag = child.localName?.toLowerCase() ?? '';
      if (_hiddenTags.contains(tag)) continue;
      if (context.footnotes?.isNoteElement(child) == true) continue;

      final declarations = context.sheets.declarationsFor(child);
      if (_isHidden(declarations)) continue;
      final styled = style.apply(declarations);

      switch (tag) {
        case 'br':
          content.runs.add(InlineRun(
            '\n',
            bold: styled.bold,
            italic: styled.italic,
            color: styled.color,
            fontSize: styled.fontSize,
          ));
        case 'img':
          final image = _imageFrom(child, context.resources);
          if (image != null) content.images.add(image);
        case 'audio' || 'video':
          final media = _mediaFrom(child, context);
          if (media != null) content.media.add(media);
        case 'a':
          final number = context.footnotes?.refNumber(child);
          if (number != null) {
            content.runs.add(InlineRun(
              '$number',
              superscript: true,
              footnoteRef: number,
            ));
          } else {
            _collectInline(child, content, styled, context);
          }
        case 'svg':
          final image = _svgImage(child, context.resources);
          if (image != null) content.images.add(image);
        case 'b' || 'strong':
          _collectInline(child, content, styled.copyWith(bold: true), context);
        case 'i' || 'em' || 'cite':
          _collectInline(child, content, styled.copyWith(italic: true), context);
        case 'u' || 'ins':
          _collectInline(child, content, styled.copyWith(underline: true), context);
        case 's' || 'strike' || 'del':
          _collectInline(child, content, styled.copyWith(strike: true), context);
        case 'sup':
          _collectInline(child, content, styled.copyWith(superscript: true), context);
        case 'sub':
          _collectInline(child, content, styled.copyWith(subscript: true), context);
        case 'code' || 'kbd' || 'samp' || 'tt':
          _collectInline(child, content, styled.copyWith(code: true), context);
        case 'mark':
          _collectInline(
            child,
            content,
            styled.copyWith(highlight: styled.highlight ?? 0xFFFFF176),
            context,
          );
        case 'font':
          final raw = child.attributes['color'];
          _collectInline(
            child,
            content,
            styled.copyWith(color: styled.color ?? _parseColor(raw)),
            context,
          );
        case 'script' || 'style' || 'noscript' || 'template':
          break;
        default:
          _collectInline(child, content, styled, context);
      }
    }
  }

  static TableBlock? _readTable(dom.Element table) {
    final rows = <List<String>>[];
    var headerRow = false;
    for (final tr in table.querySelectorAll('tr')) {
      final cells = <String>[];
      var rowHasHeader = false;
      for (final cell in tr.children) {
        final name = cell.localName?.toLowerCase();
        if (name != 'td' && name != 'th') continue;
        if (name == 'th') rowHasHeader = true;
        cells.add(_normalizeWhitespace(cell.text).trim());
      }
      if (cells.isEmpty) continue;
      if (rows.isEmpty) headerRow = rowHasHeader;
      rows.add(cells);
    }
    if (rows.isEmpty) return null;
    return TableBlock(rows, headerRow: headerRow || rows.length > 1);
  }

  static ImageBlock? _imageFrom(
    dom.Element element,
    HtmlResourceResolver? resources,
  ) {
    final source = element.attributes['src'] ??
        element.attributes['xlink:href'] ??
        element.attributes['href'];
    if (source == null || source.trim().isEmpty) return null;
    final trimmed = source.trim();
    if (trimmed.startsWith('#')) return null;

    Uint8List? bytes;
    String? mime = element.attributes['type'];
    if (trimmed.startsWith('data:')) {
      try {
        final uri = Uri.parse(trimmed);
        bytes = uri.data?.contentAsBytes();
        mime = uri.data?.mimeType ?? mime;
      } catch (_) {
        return null;
      }
    } else if (resources != null) {
      final resource = resources(trimmed);
      if (resource != null) {
        bytes = resource.bytes;
        mime = resource.mimeType ?? mime;
      }
    }
    if (bytes == null || bytes.isEmpty) return null;

    final alt = (element.attributes['alt'] ?? element.attributes['title'] ?? '').trim();
    final width = _imageWidth(element);
    return ImageBlock(
      bytes,
      mimeType: _normalizeMime(mime, bytes),
      alt: alt,
      width: width,
    );
  }

  /// 处理 `<svg><image xlink:href="..."/></svg>` 形式的封面与插图。
  static ImageBlock? _svgImage(
    dom.Element svg,
    HtmlResourceResolver? resources,
  ) {
    if (svg.localName?.toLowerCase() == 'image') {
      return _imageFrom(svg, resources);
    }
    final image = svg.querySelector('image');
    if (image == null) return null;
    return _imageFrom(image, resources);
  }

  static const int _maxMediaBytes = 20 * 1024 * 1024;

  /// 读取 `<audio>` / `<video>`（含其 `<source>` 子元素）。
  static MediaBlock? _mediaFrom(dom.Element element, _ReadContext context) {
    final kind = element.localName?.toLowerCase() == 'video'
        ? MediaKind.video
        : MediaKind.audio;
    var source = element.attributes['src'];
    var declared = element.attributes['type'];
    if (source == null || source.trim().isEmpty) {
      final child = element.querySelector('source');
      if (child != null) {
        source = child.attributes['src'];
        declared = child.attributes['type'] ?? declared;
      }
    }
    if (source == null || source.trim().isEmpty) return null;
    final trimmed = source.trim();

    Uint8List? bytes;
    if (trimmed.startsWith('data:')) {
      try {
        bytes = Uri.parse(trimmed).data?.contentAsBytes();
      } catch (_) {
        bytes = null;
      }
    } else if (context.resources != null) {
      bytes = context.resources!(trimmed)?.bytes;
    }
    if (bytes == null || bytes.isEmpty) {
      _addNotice(context.notices, '部分音频/视频使用相对路径或外链，无法读取，已跳过。');
      return null;
    }
    if (bytes.length > _maxMediaBytes) {
      _addNotice(context.notices, '有音频/视频文件超过 20 MB，已跳过嵌入。');
      return null;
    }
    final title = (element.attributes['title'] ??
            element.attributes['aria-label'] ??
            '')
        .trim();
    return MediaBlock(
      bytes,
      kind: kind,
      mimeType: _mediaMime(declared, trimmed, kind),
      title: title,
    );
  }

  static String _mediaMime(String? declared, String source, MediaKind kind) {
    final value = declared?.toLowerCase().trim();
    if (value != null &&
        (value.startsWith('audio/') || value.startsWith('video/'))) {
      return value;
    }
    final path = source.toLowerCase().split('?').first;
    if (path.startsWith('data:')) {
      final mime = path.substring(5).split(';').first;
      if (mime.startsWith('audio/') || mime.startsWith('video/')) return mime;
    }
    final dot = path.lastIndexOf('.');
    final extension = dot < 0 ? '' : path.substring(dot);
    return switch (extension) {
      '.mp3' => 'audio/mpeg',
      '.m4a' => 'audio/mp4',
      '.aac' => 'audio/aac',
      '.ogg' || '.oga' => 'audio/ogg',
      '.wav' => 'audio/wav',
      '.flac' => 'audio/flac',
      '.mp4' || '.m4v' => 'video/mp4',
      '.webm' => 'video/webm',
      '.ogv' => 'video/ogg',
      '.mov' => 'video/quicktime',
      _ => kind == MediaKind.video ? 'video/mp4' : 'audio/mpeg',
    };
  }

  static double? _imageWidth(dom.Element element) {
    final raw = element.attributes['width'];
    final match = raw == null ? null : RegExp(r'([\d.]+)').firstMatch(raw);
    if (match != null) {
      final value = double.tryParse(match.group(1)!);
      if (value != null && value > 0) return value;
    }
    final style = element.attributes['style'];
    if (style != null) {
      final widthMatch = RegExp(r'width\s*:\s*([\d.]+)px').firstMatch(style);
      final value = widthMatch == null ? null : double.tryParse(widthMatch.group(1)!);
      if (value != null && value > 0) return value;
    }
    return null;
  }

  static String _normalizeMime(String? mime, Uint8List bytes) {
    final value = mime?.toLowerCase().trim();
    if (value != null && value.startsWith('image/')) return value;
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return 'image/png';
    }
    if (bytes.length >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
      return 'image/jpeg';
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46) {
      return 'image/gif';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return 'image/webp';
    }
    final head = utf8.decode(bytes.take(512).toList(), allowMalformed: true).trimLeft();
    if (head.startsWith('<svg') || (head.startsWith('<?xml') && head.contains('<svg'))) {
      return 'image/svg+xml';
    }
    return 'image/png';
  }

  static bool _isHidden(Map<String, String> declarations) {
    final display = declarations['display']?.toLowerCase().trim();
    if (display == 'none') return true;
    final visibility = declarations['visibility']?.toLowerCase().trim();
    return visibility == 'hidden';
  }

  static DocTextAlign? _textAlign(Map<String, String> declarations) {
    final value = declarations['text-align']?.toLowerCase().trim();
    switch (value) {
      case 'center':
        return DocTextAlign.center;
      case 'right' || 'end':
        return DocTextAlign.right;
      case 'justify':
        return DocTextAlign.justify;
      case 'left' || 'start':
        return DocTextAlign.left;
      default:
        return null;
    }
  }

  static double? _textIndent(Map<String, String> declarations) {
    final raw = declarations['text-indent'] ?? declarations['margin-left'];
    if (raw == null) return null;
    final match = RegExp(r'(-?[\d.]+)\s*(px|pt|em|rem)?', caseSensitive: false)
        .firstMatch(raw.trim());
    if (match == null) return null;
    final value = double.tryParse(match.group(1)!);
    if (value == null || value <= 0) return null;
    final unit = (match.group(2) ?? 'px').toLowerCase();
    final em = switch (unit) {
      'em' || 'rem' => value,
      'pt' => value * 96 / 72 / 16,
      _ => value / 16,
    };
    return em > 8 ? 8 : em;
  }

  static int? _parseColor(String? raw) {
    if (raw == null) return null;
    var value = raw.trim().toLowerCase();
    if (value.isEmpty || value == 'inherit' || value == 'currentcolor' || value == 'transparent') {
      return null;
    }
    if (value.startsWith('#')) {
      value = value.substring(1);
      if (value.length == 3) {
        value = value.split('').map((char) => '$char$char').join();
      }
      if (value.length == 8) {
        // CSS 的 #RRGGBBAA → ARGB
        value = '${value.substring(6)}${value.substring(0, 6)}';
      }
      if (value.length == 6) {
        final parsed = int.tryParse(value, radix: 16);
        if (parsed != null) return 0xFF000000 | parsed;
      }
      return null;
    }
    final rgb = RegExp(r'rgba?\(([^)]+)\)').firstMatch(value);
    if (rgb != null) {
      final parts = rgb.group(1)!.split(',').map((e) => e.trim()).toList();
      if (parts.length >= 3) {
        int? channel(String part) {
          if (part.endsWith('%')) {
            final percent = double.tryParse(part.substring(0, part.length - 1));
            return percent == null ? null : (percent * 255 / 100).round().clamp(0, 255);
          }
          return int.tryParse(part)?.clamp(0, 255);
        }

        final r = channel(parts[0]);
        final g = channel(parts[1]);
        final b = channel(parts[2]);
        if (r != null && g != null && b != null) {
          return 0xFF000000 | (r << 16) | (g << 8) | b;
        }
      }
      return null;
    }
    return _namedColors[value];
  }

  static double? _parseFontSize(String? raw, double? inherited) {
    if (raw == null) return null;
    final value = raw.trim().toLowerCase();
    final match = RegExp(r'([\d.]+)\s*(px|pt|em|rem|%)?').firstMatch(value);
    if (match == null) return null;
    final number = double.tryParse(match.group(1)!);
    if (number == null || number <= 0) return null;
    final unit = match.group(2) ?? 'px';
    final base = inherited ?? 16;
    final size = switch (unit) {
      'em' || 'rem' => number * base,
      '%' => number * base / 100,
      'pt' => number * 96 / 72,
      _ => number,
    };
    return size.clamp(6, 96).toDouble();
  }

  static InlineRun _styledRun(String text, _InlineStyle style) {
    return InlineRun(
      text,
      bold: style.bold,
      italic: style.italic,
      code: style.code,
      underline: style.underline,
      strike: style.strike,
      superscript: style.superscript,
      subscript: style.subscript,
      color: style.color,
      highlight: style.highlight,
      fontSize: style.fontSize,
    );
  }

  static void _mergeRuns(List<InlineRun> runs) {
    final merged = <InlineRun>[];
    for (final run in runs) {
      if (run.text.isEmpty) continue;
      if (merged.isNotEmpty && merged.last.sameFormat(run)) {
        merged.last = merged.last.copyWith(text: merged.last.text + run.text);
      } else {
        merged.add(run);
      }
    }
    if (merged.isNotEmpty) {
      merged[0] = merged[0].copyWith(text: merged[0].text.trimLeft());
      merged[merged.length - 1] =
          merged.last.copyWith(text: merged.last.text.trimRight());
      merged.removeWhere((run) => run.text.isEmpty);
    }
  }

  static String _normalizeWhitespace(String text) {
    return text.replaceAll(RegExp(r'[\t\r\n ]+'), ' ');
  }

  static const _hiddenTags = {
    'script',
    'style',
    'noscript',
    'template',
    'head',
  };

  static const _namedColors = {
    'black': 0xFF000000,
    'white': 0xFFFFFFFF,
    'red': 0xFFFF0000,
    'green': 0xFF008000,
    'blue': 0xFF0000FF,
    'gray': 0xFF808080,
    'grey': 0xFF808080,
    'silver': 0xFFC0C0C0,
    'maroon': 0xFF800000,
    'olive': 0xFF808000,
    'lime': 0xFF00FF00,
    'aqua': 0xFF00FFFF,
    'teal': 0xFF008080,
    'navy': 0xFF000080,
    'fuchsia': 0xFFFF00FF,
    'purple': 0xFF800080,
    'orange': 0xFFFFA500,
    'yellow': 0xFFFFFF00,
  };
}

class _ReadContext {
  const _ReadContext({
    required this.sheets,
    this.resources,
    this.inline = const _InlineStyle(),
    this.align,
    this.indent = 0,
    this.quote = false,
    this.footnotes,
    this.notices = const [],
  });

  final _StyleSheets sheets;
  final HtmlResourceResolver? resources;
  final _InlineStyle inline;
  final DocTextAlign? align;
  final double indent;
  final bool quote;
  final _Footnotes? footnotes;
  final List<String> notices;

  _ReadContext copyWith({
    _InlineStyle? style,
    double? indent,
    bool? quote,
  }) {
    return _ReadContext(
      sheets: sheets,
      resources: resources,
      inline: style ?? inline,
      align: align,
      indent: indent ?? this.indent,
      quote: quote ?? this.quote,
      footnotes: footnotes,
      notices: notices,
    );
  }
}

class _InlineStyle {
  const _InlineStyle({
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
  });

  final bool bold;
  final bool italic;
  final bool code;
  final bool underline;
  final bool strike;
  final bool superscript;
  final bool subscript;
  final int? color;
  final int? highlight;
  final double? fontSize;

  _InlineStyle apply(Map<String, String> declarations) {
    var next = this;

    final weight = declarations['font-weight']?.toLowerCase().trim();
    if (weight != null) {
      final numeric = int.tryParse(weight);
      if (weight == 'bold' ||
          weight == 'bolder' ||
          (numeric != null && numeric >= 600)) {
        next = next.copyWith(bold: true);
      }
    }

    final fontStyle = declarations['font-style']?.toLowerCase().trim();
    if (fontStyle == 'italic' || fontStyle == 'oblique') {
      next = next.copyWith(italic: true);
    }

    final decoration = declarations['text-decoration']?.toLowerCase() ?? '';
    if (decoration.contains('underline')) next = next.copyWith(underline: true);
    if (decoration.contains('line-through')) next = next.copyWith(strike: true);

    final vertical = declarations['vertical-align']?.toLowerCase().trim();
    if (vertical == 'super') {
      next = next.copyWith(superscript: true, subscript: false);
    } else if (vertical == 'sub') {
      next = next.copyWith(subscript: true, superscript: false);
    }

    final color = HtmlReader._parseColor(declarations['color']);
    if (color != null) next = next.copyWith(color: color);

    final background =
        HtmlReader._parseColor(declarations['background-color'] ?? declarations['background']);
    if (background != null) next = next.copyWith(highlight: background);

    final fontSize = HtmlReader._parseFontSize(declarations['font-size'], next.fontSize);
    if (fontSize != null) next = next.copyWith(fontSize: fontSize);

    return next;
  }

  _InlineStyle copyWith({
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
  }) {
    return _InlineStyle(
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
    );
  }
}

class _InlineContent {
  final List<InlineRun> runs = [];
  final List<ImageBlock> images = [];
  final List<MediaBlock> media = [];
}

/// 收集脚注元素与正文引用，按引用顺序编号。
class _Footnotes {
  _Footnotes._(this._numbers, this._noteElements, this._entries);

  final Map<dom.Element, int> _numbers;
  final Set<dom.Element> _noteElements;
  final List<_FootnoteEntry> _entries;

  bool get hasNotes => _entries.isNotEmpty;

  int get count => _entries.length;

  int? refNumber(dom.Element element) => _numbers[element];

  bool isNoteElement(dom.Element element) => _noteElements.contains(element);

  static _Footnotes collect(dom.Document document) {
    final candidates = document
        .querySelectorAll('aside, li, div, section, p')
        .where(_isNoteElement)
        .toList();
    if (candidates.isEmpty) {
      return _Footnotes._(
        Map<dom.Element, int>.identity(),
        Set<dom.Element>.identity(),
        const [],
      );
    }
    final candidateSet = Set<dom.Element>.identity()..addAll(candidates);
    // 去掉包含其它脚注元素的容器（如 .footnotes 包裹多个 li）。
    final deepest = candidates
        .where((element) =>
            !element.querySelectorAll('*').any(candidateSet.contains))
        .toList();
    final noteElements = Set<dom.Element>.identity()..addAll(deepest);

    final byId = <String, dom.Element>{};
    for (final element in deepest) {
      final id = element.id;
      if (id.isNotEmpty) byId[id] = element;
    }

    final numbers = Map<dom.Element, int>.identity();
    final noteNumbers = Map<dom.Element, int>.identity();
    final entries = <_FootnoteEntry>[];
    var next = 1;

    for (final anchor in document.querySelectorAll('a')) {
      final href = anchor.attributes['href'] ?? '';
      if (!href.startsWith('#')) continue;
      final raw = href.substring(1).split('#').first;
      String id;
      try {
        id = Uri.decodeComponent(raw);
      } catch (_) {
        id = raw;
      }
      final note = byId[id];
      if (note == null) continue;
      var number = noteNumbers[note];
      if (number == null) {
        number = next++;
        noteNumbers[note] = number;
        entries.add(_FootnoteEntry(number, note));
      }
      numbers[anchor] = number;
    }

    // 没有正文引用的脚注排在最后，避免内容丢失。
    for (final element in deepest) {
      if (noteNumbers.containsKey(element)) continue;
      final number = next++;
      noteNumbers[element] = number;
      entries.add(_FootnoteEntry(number, element));
    }
    entries.sort((a, b) => a.number.compareTo(b.number));

    return _Footnotes._(numbers, noteElements, entries);
  }

  List<_FootnoteData> readNotes(
    _StyleSheets sheets,
    HtmlResourceResolver? resources,
    List<String> notices,
  ) {
    final result = <_FootnoteData>[];
    for (final entry in _entries) {
      final context = _ReadContext(
        sheets: sheets,
        resources: resources,
        notices: notices,
      );
      final content = HtmlReader._inlineContent(entry.element, context);
      if (content.runs.isNotEmpty) {
        result.add(_FootnoteData(entry.number, content.runs));
        continue;
      }
      final text = HtmlReader._normalizeWhitespace(entry.element.text).trim();
      if (text.isEmpty) continue;
      result.add(_FootnoteData(entry.number, [InlineRun(text)]));
    }
    return result;
  }

  static bool _isNoteElement(dom.Element element) {
    if (_hasNoteMarker(element)) return true;
    // EPUB 2 常见结构：<div class="footnotes"><ol><li id="fn1">…
    if (element.localName == 'li') {
      var parent = element.parent;
      while (parent is dom.Element) {
        if (_hasNoteMarker(parent)) return true;
        parent = parent.parent;
      }
    }
    return false;
  }

  static bool _hasNoteMarker(dom.Element element) {
    final types = (element.attributes['epub:type'] ?? '')
        .toLowerCase()
        .split(RegExp(r'\s+'));
    if (types.contains('footnote') || types.contains('endnote')) return true;
    final roles = (element.attributes['role'] ?? '')
        .toLowerCase()
        .split(RegExp(r'\s+'));
    if (roles.contains('doc-footnote') || roles.contains('doc-endnote')) {
      return true;
    }
    for (final name in element.classes) {
      final value = name.toLowerCase();
      if (value.contains('footnote') || value.contains('endnote')) return true;
    }
    return false;
  }
}

class _FootnoteEntry {
  const _FootnoteEntry(this.number, this.element);

  final int number;
  final dom.Element element;
}

class _FootnoteData {
  const _FootnoteData(this.number, this.runs);

  final int number;
  final List<InlineRun> runs;
}

class _StyleSheets {
  _StyleSheets(this._sheets);

  factory _StyleSheets.load(
    dom.Document document,
    HtmlResourceResolver? resources,
  ) {
    final sheets = <SimpleCss>[];
    for (final style in document.querySelectorAll('style')) {
      final css = style.text;
      if (css.trim().isNotEmpty) sheets.add(SimpleCss.parse(css));
    }
    for (final link in document.querySelectorAll('link')) {
      final rel = (link.attributes['rel'] ?? '').toLowerCase();
      if (!rel.contains('stylesheet')) continue;
      final href = link.attributes['href'];
      if (href == null || href.trim().isEmpty) continue;
      final resource = resources?.call(href.trim());
      if (resource == null || resource.bytes.isEmpty) continue;
      final css = utf8.decode(resource.bytes, allowMalformed: true);
      if (css.trim().isNotEmpty) sheets.add(SimpleCss.parse(css));
    }
    return _StyleSheets(sheets);
  }

  final List<SimpleCss> _sheets;

  Map<String, String> declarationsFor(dom.Element element) {
    if (_sheets.isEmpty) {
      final inline = element.attributes['style'];
      return inline == null || inline.trim().isEmpty
          ? const {}
          : SimpleCss.parseDeclarations(inline);
    }
    final merged = <String, String>{};
    for (final sheet in _sheets) {
      merged.addAll(sheet.declarationsFor(element));
    }
    return merged;
  }
}
