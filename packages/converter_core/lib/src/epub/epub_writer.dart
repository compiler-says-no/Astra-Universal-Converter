import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:image/image.dart' as img;

import '../internal/xml_utils.dart';
import '../models.dart';

/// 把中间文档写成 EPUB 3（XHTML + OPF + NAV），不依赖任何外部工具。
///
/// 以一级标题分章；没有一级标题时写成单章。图片会归一化为 EPUB 通用格式后
/// 打包进 OEBPS/images，并在清单中登记；常用字符样式与段落对齐会写入 XHTML。
class EpubWriter {
  static Uint8List write(DocModel document, {String language = 'zh-CN'}) {
    final bookTitle = document.title.trim().isEmpty ? '未命名文档' : document.title.trim();
    final chapters = _splitChapters(document);
    final registry = _ImageRegistry();
    final mediaRegistry = _MediaRegistry();

    // 先确定每条脚注所在章节，便于正文引用生成跨文件链接。
    final footnoteFiles = <int, String>{};
    for (var i = 0; i < chapters.length; i++) {
      for (final block in chapters[i].blocks) {
        if (block is FootnoteBlock) {
          footnoteFiles[block.number] = 'chapter${i + 1}.xhtml';
        }
      }
    }

    final chapterFiles = <String, String>{};
    final chapterTitles = <String>[];
    for (var i = 0; i < chapters.length; i++) {
      final chapter = chapters[i];
      final chapterTitle = chapter.title ?? (i == 0 ? bookTitle : '第 ${i + 1} 章');
      chapterTitles.add(chapterTitle);
      final fileName = 'chapter${i + 1}.xhtml';
      chapterFiles[fileName] = _chapterXhtml(
        chapterTitle,
        chapter.blocks,
        registry,
        mediaRegistry,
        footnoteFiles,
        fileName,
      );
    }

    final archive = Archive();
    void add(String name, String content, {bool store = false}) {
      final bytes = utf8.encode(content);
      final file = ArchiveFile.bytes(name, bytes);
      if (store) file.compression = CompressionType.none;
      archive.addFile(file);
    }

    add('mimetype', 'application/epub+zip', store: true);
    add('META-INF/container.xml', _containerXml);
    add('OEBPS/style.css', _styleCss);

    final manifest = StringBuffer()
      ..writeln('    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>')
      ..writeln('    <item id="css" href="style.css" media-type="text/css"/>');
    final spine = StringBuffer();
    final navItems = StringBuffer();

    for (final image in registry.images) {
      final path = 'images/${image.fileName}';
      final file = ArchiveFile.bytes('OEBPS/$path', image.data);
      archive.addFile(file);
      manifest.writeln(
        '    <item id="${image.id}" href="$path" media-type="${image.mimeType}"/>',
      );
    }

    for (final media in mediaRegistry.items) {
      final file = ArchiveFile.bytes('OEBPS/${media.path}', media.data);
      archive.addFile(file);
      manifest.writeln(
        '    <item id="${media.id}" href="${media.path}" media-type="${media.mimeType}"/>',
      );
    }

    for (var i = 0; i < chapterFiles.length; i++) {
      final fileName = 'chapter${i + 1}.xhtml';
      add('OEBPS/$fileName', chapterFiles[fileName]!);
      manifest.writeln(
        '    <item id="c${i + 1}" href="$fileName" media-type="application/xhtml+xml"/>',
      );
      spine.writeln('    <itemref idref="c${i + 1}"/>');
      navItems.writeln(
        '      <li><a href="$fileName">${xmlEscape(chapterTitles[i])}</a></li>',
      );
    }

    add(
      'OEBPS/nav.xhtml',
      '''
<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="$language" lang="$language">
<head>
  <meta charset="utf-8"/>
  <title>${xmlEscape(bookTitle)}</title>
  <link rel="stylesheet" type="text/css" href="style.css"/>
</head>
<body>
  <nav epub:type="toc" id="toc">
    <h1>目录</h1>
    <ol>
$navItems    </ol>
  </nav>
</body>
</html>
''',
    );

    final modified = DateTime.now().toUtc().toIso8601String().split('.').first;
    final identifier = 'urn:uuid:universal-converter-${DateTime.now().microsecondsSinceEpoch}';
    add(
      'OEBPS/content.opf',
      '''
<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid" xml:lang="$language">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="bookid">$identifier</dc:identifier>
    <dc:title>${xmlEscape(bookTitle)}</dc:title>
    <dc:language>$language</dc:language>
    <meta property="dcterms:modified">$modified</meta>
  </metadata>
  <manifest>
$manifest  </manifest>
  <spine>
$spine  </spine>
</package>
''',
    );

    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  static List<_Chapter> _splitChapters(DocModel document) {
    final chapters = <_Chapter>[];
    var current = _Chapter(title: null, blocks: <DocBlock>[]);
    for (final block in document.blocks) {
      if (block is HeadingBlock && block.level == 1 && current.blocks.isNotEmpty) {
        chapters.add(current);
        current = _Chapter(title: _plainText(block.runs), blocks: <DocBlock>[block]);
      } else {
        current.blocks.add(block);
      }
    }
    if (current.blocks.isNotEmpty || chapters.isEmpty) {
      chapters.add(current);
    }
    return chapters;
  }

  static String _chapterXhtml(
    String title,
    List<DocBlock> blocks,
    _ImageRegistry registry,
    _MediaRegistry media,
    Map<int, String> footnoteFiles,
    String fileName,
  ) {
    final body = StringBuffer();
    for (final block in blocks) {
      body.writeln(_blockXhtml(
        block,
        registry,
        media,
        footnoteFiles,
        fileName,
      ));
    }
    return '''
<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html>
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
  <meta charset="utf-8"/>
  <title>${xmlEscape(title)}</title>
  <link rel="stylesheet" type="text/css" href="style.css"/>
</head>
<body>
$body</body>
</html>
''';
  }

  static String _blockXhtml(
    DocBlock block,
    _ImageRegistry registry,
    _MediaRegistry media,
    Map<int, String> footnoteFiles,
    String fileName,
  ) {
    switch (block) {
      case HeadingBlock():
        final align = _alignStyle(block.align);
        return '<h${block.level}$align>${_inlineXhtml(block.runs, footnoteFiles, fileName)}</h${block.level}>';
      case ParagraphBlock():
        final content = _inlineXhtml(block.runs, footnoteFiles, fileName);
        final styles = <String>[];
        final align = _alignValue(block.align);
        if (align != null) styles.add('text-align:$align');
        if (block.indent > 0) {
          styles.add('text-indent:${_formatNumber(block.indent)}em');
        }
        final attributes = styles.isEmpty ? '' : ' style="${styles.join(';')}"';
        return block.quote
            ? '<blockquote><p$attributes>$content</p></blockquote>'
            : '<p$attributes>$content</p>';
      case ListBlock():
        final tag = block.ordered ? 'ol' : 'ul';
        final items = block.items
            .map((runs) =>
                '  <li>${_inlineXhtml(runs, footnoteFiles, fileName)}</li>')
            .join('\n');
        return '<$tag>\n$items\n</$tag>';
      case TableBlock():
        final rows = StringBuffer();
        for (var i = 0; i < block.rows.length; i++) {
          final isHeader = block.headerRow && i == 0;
          final cellTag = isHeader ? 'th' : 'td';
          final cells = block.rows[i]
              .map((cell) => '<$cellTag>${xmlEscape(cell)}</$cellTag>')
              .join();
          rows.writeln('    <tr>$cells</tr>');
        }
        return '<table>\n$rows  </table>';
      case CodeBlock():
        return '<pre><code>${xmlEscape(block.text)}</code></pre>';
      case ImageBlock():
        return _imageXhtml(block, registry);
      case MediaBlock():
        return _mediaXhtml(block, media);
      case PageBreakBlock():
        return '<div style="page-break-before: always"></div>';
      case FootnoteBlock():
        final content = _inlineXhtml(block.runs, footnoteFiles, fileName);
        return '<aside class="footnote" epub:type="footnote" id="fn-${block.number}">'
            '<p><span class="footnote-number">${block.number}</span>$content</p></aside>';
    }
  }

  static String _mediaXhtml(MediaBlock block, _MediaRegistry media) {
    final registered = media.register(block);
    if (registered == null) {
      return '<p class="media-missing">${xmlEscape(block.description)}</p>';
    }
    final tag = block.kind == MediaKind.video ? 'video' : 'audio';
    final description = xmlEscape(block.description);
    return '<figure class="media">'
        '<$tag controls="controls" src="${registered.path}" '
        'type="${xmlEscape(registered.mimeType)}">$description</$tag>'
        '<figcaption>$description</figcaption></figure>';
  }

  static String _imageXhtml(ImageBlock block, _ImageRegistry registry) {
    final registered = registry.register(block);
    if (registered == null) {
      return '<p class="image-missing">${xmlEscape('[图片：${block.description}]')}</p>';
    }
    final alt = block.alt.trim().isEmpty ? '图片' : block.alt.trim();
    final widthStyle =
        block.width == null || block.width! <= 0 ? '' : ' style="width:${_formatNumber(block.width!)}px"';
    final image =
        '<img src="images/${registered.fileName}" alt="${xmlEscape(alt)}"$widthStyle/>';
    final caption = block.caption?.trim();
    if (caption != null && caption.isNotEmpty) {
      return '<figure class="image">$image<figcaption>${xmlEscape(caption)}</figcaption></figure>';
    }
    return '<figure class="image">$image</figure>';
  }

  static String _inlineXhtml(
    List<InlineRun> runs,
    Map<int, String> footnoteFiles,
    String fileName,
  ) {
    final buffer = StringBuffer();
    for (final run in runs) {
      final ref = run.footnoteRef;
      if (ref != null) {
        final targetFile = footnoteFiles[ref];
        final href = targetFile == null || targetFile == fileName
            ? '#fn-$ref'
            : '$targetFile#fn-$ref';
        final label = xmlEscape(run.text.isEmpty ? '$ref' : run.text);
        buffer.write('<sup><a epub:type="noteref" role="doc-noteref" '
            'href="$href" id="fnref-$ref">$label</a></sup>');
        continue;
      }
      var html = run.text.split('\n').map(xmlEscape).join('<br/>');
      if (run.code) html = '<code>$html</code>';
      if (run.italic) html = '<em>$html</em>';
      if (run.bold) html = '<strong>$html</strong>';
      if (run.underline) html = '<u>$html</u>';
      if (run.strike) html = '<s>$html</s>';
      if (run.superscript) html = '<sup>$html</sup>';
      if (run.subscript) html = '<sub>$html</sub>';

      final styles = <String>[];
      final color = _hexColor(run.color);
      if (color != null) styles.add('color:#$color');
      final highlight = _hexColor(run.highlight);
      if (highlight != null) styles.add('background-color:#$highlight');
      if (run.fontSize != null && run.fontSize! > 0) {
        styles.add('font-size:${_formatNumber(run.fontSize!)}px');
      }
      if (styles.isNotEmpty) {
        html = '<span style="${styles.join(';')}">$html</span>';
      }
      buffer.write(html);
    }
    return buffer.toString();
  }

  static String _alignStyle(DocTextAlign? align) {
    final value = _alignValue(align);
    return value == null ? '' : ' style="text-align:$value"';
  }

  static String? _alignValue(DocTextAlign? align) {
    return switch (align) {
      DocTextAlign.center => 'center',
      DocTextAlign.right => 'right',
      DocTextAlign.justify => 'justify',
      _ => null,
    };
  }

  static String? _hexColor(int? value) {
    if (value == null) return null;
    return (value & 0xFFFFFF).toRadixString(16).padLeft(6, '0');
  }

  static String _formatNumber(double value) {
    return value == value.roundToDouble()
        ? value.round().toString()
        : value.toStringAsFixed(2);
  }

  static String _plainText(List<InlineRun> runs) =>
      runs.map((run) => run.text).join().trim();

  static const _containerXml = '''
<?xml version="1.0" encoding="utf-8"?>
<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
''';

  static const _styleCss = '''
html, body { margin: 0; padding: 0; }
body {
  font-family: "PingFang SC", "Microsoft YaHei", serif;
  line-height: 1.8;
  padding: 1em;
  color: #1f2430;
}
h1, h2, h3, h4, h5, h6 { line-height: 1.35; margin: 1.4em 0 0.6em; }
p { margin: 0.7em 0; text-indent: 0; }
blockquote {
  margin: 1em 0;
  padding: 0.4em 1em;
  border-left: 3px solid #c9cfdc;
  color: #59606f;
}
ul, ol { padding-left: 1.6em; }
table { border-collapse: collapse; margin: 1em 0; width: 100%; }
th, td { border: 1px solid #c9cfdc; padding: 0.45em 0.6em; text-align: left; }
th { background: #f3f5fa; }
pre {
  background: #f5f6f9;
  padding: 0.9em;
  overflow-x: auto;
  border-radius: 4px;
}
code { font-family: "SF Mono", Menlo, Consolas, monospace; font-size: 0.92em; }
figure.image { margin: 1.2em 0; text-align: center; }
figure.image img { max-width: 100%; height: auto; }
figure.media { margin: 1.2em 0; text-align: center; }
figure.media audio, figure.media video { max-width: 100%; }
figcaption { margin-top: 0.4em; font-size: 0.88em; color: #59606f; }
sup, sub { font-size: 0.72em; line-height: 0; }
mark { background-color: #fff176; }
.image-missing { color: #8a91a3; text-align: center; }
.media-missing { color: #8a91a3; text-align: center; }
aside.footnote {
  margin: 0.6em 0;
  padding-left: 1.2em;
  font-size: 0.88em;
  color: #59606f;
}
.footnote-number { font-weight: 600; margin-right: 0.35em; }
''';
}

class _Chapter {
  _Chapter({required this.title, required this.blocks});

  final String? title;
  final List<DocBlock> blocks;
}

class _EmbeddedImage {
  _EmbeddedImage({
    required this.id,
    required this.fileName,
    required this.mimeType,
    required this.data,
  });

  final String id;
  final String fileName;
  final String mimeType;
  final Uint8List data;
}

/// 收集并归一化章节中的图片，保证同一张图只写入一次。
class _ImageRegistry {
  final List<_EmbeddedImage> images = [];
  final Map<String, _EmbeddedImage> _byKey = {};

  _EmbeddedImage? register(ImageBlock block) {
    final prepared = _prepare(block);
    if (prepared == null) return null;
    final key = _signature(prepared.data);
    final existing = _byKey[key];
    if (existing != null) return existing;

    final index = images.length + 1;
    final image = _EmbeddedImage(
      id: 'img$index',
      fileName: 'image$index.${prepared.extension}',
      mimeType: prepared.mimeType,
      data: prepared.data,
    );
    images.add(image);
    _byKey[key] = image;
    return image;
  }

  static _PreparedImage? _prepare(ImageBlock block) {
    final data = block.data;
    if (data.isEmpty) return null;
    final sniffed = _sniff(data);

    if (sniffed == 'image/svg+xml') {
      return _PreparedImage(data, 'image/svg+xml', 'svg');
    }
    if (sniffed == 'image/png') {
      return _PreparedImage(data, 'image/png', 'png');
    }
    if (sniffed == 'image/jpeg') {
      return _PreparedImage(data, 'image/jpeg', 'jpg');
    }
    if (sniffed == 'image/gif') {
      return _PreparedImage(data, 'image/gif', 'gif');
    }

    // WebP 与其它格式（BMP/TIFF 等）转成 PNG，兼容绝大多数 EPUB 阅读器。
    try {
      final decoded = img.decodeImage(data);
      if (decoded != null) {
        return _PreparedImage(
          Uint8List.fromList(img.encodePng(decoded)),
          'image/png',
          'png',
        );
      }
    } catch (_) {
      // 无法解码时放弃嵌入，由调用方输出占位文字。
    }
    return null;
  }

  static String? _sniff(Uint8List data) {
    if (data.length >= 8 &&
        data[0] == 0x89 &&
        data[1] == 0x50 &&
        data[2] == 0x4E &&
        data[3] == 0x47) {
      return 'image/png';
    }
    if (data.length >= 3 && data[0] == 0xFF && data[1] == 0xD8) {
      return 'image/jpeg';
    }
    if (data.length >= 3 &&
        data[0] == 0x47 &&
        data[1] == 0x49 &&
        data[2] == 0x46) {
      return 'image/gif';
    }
    if (data.length >= 12 &&
        data[0] == 0x52 &&
        data[1] == 0x49 &&
        data[2] == 0x46 &&
        data[3] == 0x46 &&
        data[8] == 0x57 &&
        data[9] == 0x45 &&
        data[10] == 0x42 &&
        data[11] == 0x50) {
      return 'image/webp';
    }
    final head = utf8.decode(data.take(512).toList(), allowMalformed: true).trimLeft();
    if (head.startsWith('<svg') || (head.startsWith('<?xml') && head.contains('<svg'))) {
      return 'image/svg+xml';
    }
    return null;
  }

  static String _signature(Uint8List data) {
    final head = data.take(48).toList();
    final tail = data.length > 48 ? data.skip(data.length - 16).toList() : const <int>[];
    return '${data.length}:${base64Encode(head)}:${base64Encode(tail)}';
  }
}

class _PreparedImage {
  _PreparedImage(this.data, this.mimeType, this.extension);

  final Uint8List data;
  final String mimeType;
  final String extension;
}

class _EmbeddedMedia {
  _EmbeddedMedia({
    required this.id,
    required this.path,
    required this.mimeType,
    required this.data,
  });

  final String id;
  final String path;
  final String mimeType;
  final Uint8List data;
}

/// 收集音视频，按内容去重，统一写入 OEBPS/media。
class _MediaRegistry {
  final List<_EmbeddedMedia> items = [];
  final Map<String, _EmbeddedMedia> _byKey = {};

  _EmbeddedMedia? register(MediaBlock block) {
    if (block.data.isEmpty) return null;
    final mimeType = block.mimeType.isEmpty
        ? (block.kind == MediaKind.audio ? 'audio/mpeg' : 'video/mp4')
        : block.mimeType;
    final key = '$mimeType:${_ImageRegistry._signature(block.data)}';
    final existing = _byKey[key];
    if (existing != null) return existing;

    final index = items.length + 1;
    final extension = _extensionFor(mimeType, block.kind);
    final media = _EmbeddedMedia(
      id: 'media$index',
      path: 'media/media$index.$extension',
      mimeType: mimeType,
      data: block.data,
    );
    items.add(media);
    _byKey[key] = media;
    return media;
  }

  static String _extensionFor(String mimeType, MediaKind kind) {
    return switch (mimeType.toLowerCase()) {
      'audio/mpeg' => 'mp3',
      'audio/mp4' || 'audio/x-m4a' => 'm4a',
      'audio/aac' => 'aac',
      'audio/ogg' => 'ogg',
      'audio/wav' || 'audio/x-wav' => 'wav',
      'audio/flac' => 'flac',
      'video/mp4' => 'mp4',
      'video/webm' => 'webm',
      'video/ogg' => 'ogv',
      'video/quicktime' => 'mov',
      _ => kind == MediaKind.video ? 'mp4' : 'mp3',
    };
  }
}
