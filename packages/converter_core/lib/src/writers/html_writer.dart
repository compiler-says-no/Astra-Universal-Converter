import 'dart:convert';

import '../models.dart';

/// 生成独立可打开的 HTML 文档，带基础排版样式，不引用任何外部资源。
class HtmlWriter {
  static String write(DocModel model) {
    final buffer = StringBuffer()
      ..write('<!DOCTYPE html>\n<html lang="zh-CN">\n<head>\n'
          '<meta charset="utf-8">\n'
          '<meta name="viewport" content="width=device-width, initial-scale=1">\n'
          '<title>${_escape(model.title.isEmpty ? '转换结果' : model.title)}</title>\n'
          '<style>\n'
          'body{margin:0;padding:40px 20px;background:#f5f6f8;color:#1f2328;'
          'font-family:-apple-system,BlinkMacSystemFont,"Segoe UI","PingFang SC","Microsoft YaHei",sans-serif;}\n'
          'main{max-width:820px;margin:0 auto;background:#fff;padding:48px 56px;'
          'border-radius:12px;box-shadow:0 2px 12px rgba(16,24,40,.08);}\n'
          'h1,h2,h3,h4,h5,h6{line-height:1.35;color:#111827;margin:1.4em 0 .6em;}\n'
          'h1{font-size:28px;}h2{font-size:23px;}h3{font-size:19px;}\n'
          'p{margin:.7em 0;line-height:1.75;font-size:15px;}\n'
          'ul,ol{padding-left:1.6em;line-height:1.75;font-size:15px;}\n'
          'table{border-collapse:collapse;width:100%;margin:1em 0;font-size:14px;}\n'
          'th,td{border:1px solid #d0d7de;padding:8px 10px;text-align:left;vertical-align:top;}\n'
          'th{background:#f2f4f7;font-weight:600;}\n'
          'pre{background:#f6f8fa;border:1px solid #e4e8ee;border-radius:8px;'
          'padding:14px 16px;overflow:auto;font-size:13px;line-height:1.6;}\n'
          'code{font-family:ui-monospace,SFMono-Regular,Consolas,"Liberation Mono",monospace;}\n'
          'blockquote{margin:1em 0;padding:.4em 1em;border-left:3px solid #c9d1d9;color:#57606a;}\n'
          'figure.image{margin:1.2em 0;text-align:center;}\n'
          'figure.image img{max-width:100%;height:auto;}\n'
          'figcaption{margin-top:.4em;font-size:13px;color:#57606a;}\n'
          'sup,sub{font-size:.72em;line-height:0;}\n'
          'mark{background-color:#fff176;}\n'
          'figure.media{margin:1.2em 0;text-align:center;}\n'
          'figure.media audio,figure.media video{max-width:100%;}\n'
          '.footnote{margin:.6em 0;padding-left:1.6em;font-size:13px;color:#57606a;}\n'
          '.footnote sup{margin-right:.3em;}\n'
          '</style>\n</head>\n<body>\n<main>\n');

    for (final block in model.blocks) {
      switch (block) {
        case HeadingBlock():
          final level = block.level.clamp(1, 6);
          final attributes = _blockStyle(block.align, 0);
          buffer.writeln('<h$level$attributes>${_inline(block.runs)}</h$level>');
        case ParagraphBlock():
          final attributes = _blockStyle(block.align, block.indent);
          final content = _inline(block.runs);
          buffer.writeln(block.quote
              ? '<blockquote><p$attributes>$content</p></blockquote>'
              : '<p$attributes>$content</p>');
        case ListBlock():
          final tag = block.ordered ? 'ol' : 'ul';
          buffer.writeln('<$tag>');
          for (final item in block.items) {
            buffer.writeln('<li>${_inline(item)}</li>');
          }
          buffer.writeln('</$tag>');
        case TableBlock():
          if (block.rows.isEmpty) break;
          buffer.writeln('<table>');
          for (var r = 0; r < block.rows.length; r++) {
            final isHeader = block.headerRow && r == 0;
            final tag = isHeader ? 'th' : 'td';
            buffer.write('<tr>');
            for (final cell in block.rows[r]) {
              buffer.write('<$tag>${_escape(cell).replaceAll('\n', '<br>')}</$tag>');
            }
            buffer.writeln('</tr>');
          }
          buffer.writeln('</table>');
        case CodeBlock():
          buffer.writeln('<pre><code>${_escape(block.text)}</code></pre>');
        case ImageBlock():
          buffer.writeln(_image(block));
        case MediaBlock():
          buffer.writeln(_media(block));
        case PageBreakBlock():
          buffer.writeln('<div style="page-break-after: always"></div>');
        case FootnoteBlock():
          buffer.writeln('<div class="footnote" id="fn-${block.number}">'
              '<sup>${block.number}</sup> ${_inline(block.runs)}</div>');
      }
    }

    buffer.write('</main>\n</body>\n</html>\n');
    return buffer.toString();
  }

  static String _image(ImageBlock block) {
    if (block.data.isEmpty) return '';
    final mime = block.mimeType.isEmpty ? 'image/png' : block.mimeType;
    final data = base64Encode(block.data);
    final alt = _escape(block.alt.trim().isEmpty ? '图片' : block.alt.trim());
    final width = block.width == null || block.width! <= 0
        ? ''
        : ' style="width:${block.width!.round()}px"';
    final image = '<img src="data:$mime;base64,$data" alt="$alt"$width>';
    final caption = block.caption?.trim();
    if (caption != null && caption.isNotEmpty) {
      return '<figure class="image">$image'
          '<figcaption>${_escape(caption)}</figcaption></figure>';
    }
    return '<figure class="image">$image</figure>';
  }

  static String _media(MediaBlock block) {
    if (block.data.isEmpty) return '';
    final mime = block.mimeType.isEmpty
        ? (block.kind == MediaKind.audio ? 'audio/mpeg' : 'video/mp4')
        : block.mimeType;
    final tag = block.kind == MediaKind.video ? 'video' : 'audio';
    final description = _escape(block.description);
    final source = 'data:$mime;base64,${base64Encode(block.data)}';
    return '<figure class="media">'
        '<$tag controls src="$source" type="$mime">$description</$tag>'
        '<figcaption>$description</figcaption></figure>';
  }

  static String _blockStyle(DocTextAlign? align, double indent) {
    final styles = <String>[];
    final alignValue = switch (align) {
      DocTextAlign.center => 'center',
      DocTextAlign.right => 'right',
      DocTextAlign.justify => 'justify',
      _ => null,
    };
    if (alignValue != null) styles.add('text-align:$alignValue');
    if (indent > 0) styles.add('text-indent:${_number(indent)}em');
    return styles.isEmpty ? '' : ' style="${styles.join(';')}"';
  }

  static String _inline(List<InlineRun> runs) {
    final buffer = StringBuffer();
    for (final run in runs) {
      final ref = run.footnoteRef;
      if (ref != null) {
        final label = _escape(run.text.isEmpty ? '$ref' : run.text);
        buffer.write('<sup><a href="#fn-$ref" id="fnref-$ref">$label</a></sup>');
        continue;
      }
      var text = _escape(run.text).replaceAll('\n', '<br>');
      if (run.code) text = '<code>$text</code>';
      if (run.italic) text = '<em>$text</em>';
      if (run.bold) text = '<strong>$text</strong>';
      if (run.underline) text = '<u>$text</u>';
      if (run.strike) text = '<s>$text</s>';
      if (run.superscript) text = '<sup>$text</sup>';
      if (run.subscript) text = '<sub>$text</sub>';

      final styles = <String>[];
      final color = _color(run.color);
      if (color != null) styles.add('color:#$color');
      final highlight = _color(run.highlight);
      if (highlight != null) styles.add('background-color:#$highlight');
      if (run.fontSize != null && run.fontSize! > 0) {
        styles.add('font-size:${_number(run.fontSize!)}px');
      }
      if (styles.isNotEmpty) {
        text = '<span style="${styles.join(';')}">$text</span>';
      }
      buffer.write(text);
    }
    return buffer.toString();
  }

  static String? _color(int? value) =>
      value == null ? null : (value & 0xFFFFFF).toRadixString(16).padLeft(6, '0');

  static String _number(double value) => value == value.roundToDouble()
      ? value.round().toString()
      : value.toStringAsFixed(2);

  static String _escape(String text) =>
      const HtmlEscape(HtmlEscapeMode.element).convert(text);
}
