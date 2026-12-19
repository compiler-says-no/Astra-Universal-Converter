import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../html/html_reader.dart';
import '../models.dart';

/// 读取 EPUB（EPUB 2/3）：按 OPF spine 顺序解析 XHTML 章节，合并为中间文档。
///
/// 支持章节内图片（含相对路径与 SVG 包装）、封面图、外链/内嵌 CSS 的常用
/// 排版样式、脚注引用与音频/视频资源；脚本只检测不执行。带 DRM 的文件会被
/// 明确拒绝，不做任何解密。
class EpubReader {
  static DocModel read(Uint8List bytes) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw const FormatException('EPUB 文件损坏：无法读取 ZIP 容器。');
    }

    final files = <String, ArchiveFile>{};
    for (final file in archive.files) {
      if (file.isFile) files[file.name.toLowerCase()] = file;
    }

    final notices = <String>[];
    _checkDrm(files, notices);

    final containerFile = files['meta-inf/container.xml'];
    if (containerFile == null) {
      throw const FormatException('EPUB 缺少 META-INF/container.xml。');
    }
    final container = XmlDocument.parse(_textOf(containerFile));
    final rootfiles = _descendants(container, 'rootfile').toList();
    final opfPath = rootfiles.isEmpty ? null : rootfiles.first.getAttribute('full-path');
    if (opfPath == null || opfPath.isEmpty) {
      throw const FormatException('EPUB 的 container.xml 中没有 OPF 路径。');
    }

    final opfBytes = files[opfPath.toLowerCase()];
    if (opfBytes == null) {
      throw FormatException('EPUB 缺少 OPF 文件：$opfPath');
    }
    final opf = XmlDocument.parse(_textOf(opfBytes));

    var title = '';
    for (final element in _descendants(opf, 'title')) {
      final value = element.innerText.trim();
      if (value.isNotEmpty) {
        title = value;
        break;
      }
    }

    final manifest = <String, _ManifestItem>{};
    for (final item in _descendants(opf, 'item')) {
      final id = item.getAttribute('id');
      final href = item.getAttribute('href');
      if (id == null || href == null) continue;
      manifest[id] = _ManifestItem(
        href: href,
        mediaType: item.getAttribute('media-type') ?? '',
        properties: item.getAttribute('properties') ?? '',
      );
    }

    final spineIds = _descendants(opf, 'itemref')
        .map((element) => element.getAttribute('idref'))
        .whereType<String>()
        .toList();

    final baseDir = p.posix.dirname(opfPath);
    final spine = spineIds.isEmpty
        ? manifest.values.where((item) => _isHtml(item.mediaType)).toList()
        : spineIds
            .map((id) => manifest[id])
            .whereType<_ManifestItem>()
            .where((item) => _isHtml(item.mediaType))
            .toList();

    Uint8List? readFile(String absolute) =>
        files[absolute.toLowerCase()] == null
            ? null
            : Uint8List.fromList(files[absolute.toLowerCase()]!.content);

    HtmlResource? resolveFrom(String chapterPath, String href) {
      final target = _resolve(p.posix.dirname(chapterPath), href);
      if (target == null) return null;
      final data = readFile(target);
      if (data == null) return null;
      return HtmlResource(data, mimeType: _mimeTypeOf(target));
    }

    final blocks = <DocBlock>[];
    var footnoteOffset = 0;
    for (final item in spine) {
      if (item.properties.split(' ').contains('nav')) continue;
      final resolved = _resolve(baseDir, item.href);
      if (resolved == null) continue;
      final file = files[resolved.toLowerCase()];
      if (file == null) continue;
      try {
        final chapter = HtmlReader.read(
          Uint8List.fromList(file.content),
          resources: (href) => resolveFrom(resolved, href),
          notices: notices,
        );
        // 各章节的脚注编号从 1 开始，合并后需要全局连续，避免跨章重号。
        blocks.addAll(_offsetFootnotes(chapter.blocks, footnoteOffset));
        footnoteOffset += _maxFootnoteNumber(chapter.blocks);
      } catch (_) {
        // 单章解析失败不影响其余章节。
      }
    }

    final signatures = <String>{};
    for (final block in blocks) {
      if (block is ImageBlock) signatures.add(_signature(block.data));
    }
    final cover = _coverImage(opf, baseDir, files, signatures);
    if (cover != null) blocks.insert(0, cover);

    if (blocks.isEmpty) {
      throw const FormatException('EPUB 中没有可读取的正文内容。');
    }
    return DocModel(title: title, blocks: blocks, notices: notices);
  }

  static List<DocBlock> _offsetFootnotes(List<DocBlock> blocks, int offset) {
    if (offset == 0) return blocks;
    List<InlineRun> shift(List<InlineRun> runs) => [
          for (final run in runs)
            run.footnoteRef == null
                ? run
                : run.copyWith(footnoteRef: run.footnoteRef! + offset),
        ];
    return [
      for (final block in blocks)
        switch (block) {
          HeadingBlock() =>
            HeadingBlock(block.level, shift(block.runs), align: block.align),
          ParagraphBlock() => ParagraphBlock(
              shift(block.runs),
              quote: block.quote,
              align: block.align,
              indent: block.indent,
            ),
          ListBlock() => ListBlock(
              ordered: block.ordered,
              items: [for (final item in block.items) shift(item)],
            ),
          FootnoteBlock() => FootnoteBlock(block.number + offset, shift(block.runs)),
          _ => block,
        },
    ];
  }

  static int _maxFootnoteNumber(List<DocBlock> blocks) {
    var max = 0;
    void scan(List<InlineRun> runs) {
      for (final run in runs) {
        final number = run.footnoteRef;
        if (number != null && number > max) max = number;
      }
    }

    for (final block in blocks) {
      switch (block) {
        case HeadingBlock():
          scan(block.runs);
        case ParagraphBlock():
          scan(block.runs);
        case ListBlock():
          for (final item in block.items) {
            scan(item);
          }
        case FootnoteBlock():
          if (block.number > max) max = block.number;
          scan(block.runs);
        default:
          break;
      }
    }
    return max;
  }

  /// 检测 DRM。只有纯字体混淆（IDPF/Adobe 算法且仅作用于字体）才允许继续。
  static void _checkDrm(Map<String, ArchiveFile> files, List<String> notices) {
    if (files.containsKey('meta-inf/rights.xml') ||
        files.containsKey('meta-inf/license.lcpl')) {
      throw const FormatException(
        '该 EPUB 受 DRM 数字版权保护（检测到版权声明或许可证文件），无法读取。'
        '本工具不会绕过 DRM，请使用合法取得的无 DRM 版本。',
      );
    }
    final encryption = files['meta-inf/encryption.xml'];
    if (encryption == null) return;

    final entries = <({String algorithm, String uri})>[];
    try {
      final document = XmlDocument.parse(_textOf(encryption));
      final dataElements = document.descendants
          .whereType<XmlElement>()
          .where((element) => element.name.local == 'EncryptedData');
      for (final data in dataElements) {
        var algorithm = '';
        var uri = '';
        for (final element in data.descendants.whereType<XmlElement>()) {
          if (element.name.local == 'EncryptionMethod') {
            algorithm = (element.getAttribute('Algorithm') ?? '').toLowerCase();
          } else if (element.name.local == 'CipherReference') {
            uri = (element.getAttribute('URI') ?? '').toLowerCase();
          }
        }
        entries.add((algorithm: algorithm, uri: uri));
      }
    } catch (_) {
      throw const FormatException(
        '该 EPUB 带有无法识别的加密信息（META-INF/encryption.xml），'
        '可能是 DRM 保护，无法读取。本工具不会绕过 DRM。',
      );
    }
    if (entries.isEmpty) return;

    final fontOnly = entries.every((entry) {
      final isFontObfuscation = entry.algorithm.contains('idpf') ||
          entry.algorithm.contains('adobe') ||
          entry.algorithm.contains('font');
      return isFontObfuscation && _isFontPath(entry.uri);
    });
    if (fontOnly) {
      notices.add('EPUB 中的字体经过混淆保护，已忽略这些字体，不影响正文阅读。');
      return;
    }
    throw const FormatException(
      '该 EPUB 受 DRM 数字版权保护（检测到内容加密），无法读取。'
      '本工具不会绕过 DRM，请使用合法取得的无 DRM 版本。',
    );
  }

  static bool _isFontPath(String uri) {
    final path = uri.split('?').first;
    return path.endsWith('.otf') ||
        path.endsWith('.ttf') ||
        path.endsWith('.woff') ||
        path.endsWith('.woff2') ||
        path.endsWith('.eot');
  }

  static ImageBlock? _coverImage(
    XmlDocument opf,
    String baseDir,
    Map<String, ArchiveFile> files,
    Set<String> existing,
  ) {
    String? href;
    for (final item in _descendants(opf, 'item')) {
      final properties = item.getAttribute('properties') ?? '';
      if (properties.split(' ').contains('cover-image')) {
        href = item.getAttribute('href');
        if (href != null) break;
      }
    }
    if (href == null) {
      // EPUB 2 的封面声明方式：<meta name="cover" content="封面 item id"/>
      String? coverId;
      for (final meta in _descendants(opf, 'meta')) {
        if ((meta.getAttribute('name') ?? '').toLowerCase() == 'cover') {
          coverId = meta.getAttribute('content');
          if (coverId != null) break;
        }
      }
      if (coverId != null) {
        for (final item in _descendants(opf, 'item')) {
          if (item.getAttribute('id') == coverId) {
            href = item.getAttribute('href');
            if (href != null) break;
          }
          // 有些文件直接引用图片文件名。
          if (item.getAttribute('href') == coverId) {
            href = coverId;
            break;
          }
        }
      }
    }
    if (href == null || href.trim().isEmpty) return null;

    final target = _resolve(baseDir, href);
    if (target == null) return null;
    final file = files[target.toLowerCase()];
    if (file == null) return null;
    final data = Uint8List.fromList(file.content);
    if (data.isEmpty || existing.contains(_signature(data))) return null;
    return ImageBlock(
      data,
      mimeType: _mimeTypeOf(target),
      alt: '封面',
    );
  }

  static bool _isHtml(String mediaType) =>
      mediaType == 'application/xhtml+xml' ||
      mediaType == 'text/html' ||
      mediaType.isEmpty;

  static String? _resolve(String baseDir, String href) {
    final withoutFragment = href.split('#').first.split('?').first;
    if (withoutFragment.trim().isEmpty) return null;
    final uri = Uri.tryParse(withoutFragment);
    if (uri != null && uri.hasScheme) return null;
    final decoded = Uri.decodeFull(withoutFragment);
    return p.posix.normalize(p.posix.join(baseDir, decoded));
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
      case '.bmp':
        return 'image/bmp';
      case '.css':
        return 'text/css';
      case '.mp3':
        return 'audio/mpeg';
      case '.m4a':
        return 'audio/mp4';
      case '.aac':
        return 'audio/aac';
      case '.ogg' || '.oga':
        return 'audio/ogg';
      case '.wav':
        return 'audio/wav';
      case '.flac':
        return 'audio/flac';
      case '.mp4' || '.m4v':
        return 'video/mp4';
      case '.webm':
        return 'video/webm';
      case '.ogv':
        return 'video/ogg';
      case '.mov':
        return 'video/quicktime';
      default:
        return 'application/octet-stream';
    }
  }

  static String _signature(Uint8List data) {
    if (data.isEmpty) return '0';
    final head = data.take(48).toList();
    final tail = data.length > 48 ? data.skip(data.length - 16).toList() : const <int>[];
    return '${data.length}:${base64Encode(head)}:${base64Encode(tail)}';
  }

  static String _textOf(ArchiveFile file) {
    final data = Uint8List.fromList(file.content);
    if (data.length >= 3 &&
        data[0] == 0xEF &&
        data[1] == 0xBB &&
        data[2] == 0xBF) {
      return utf8.decode(data.sublist(3), allowMalformed: true);
    }
    return utf8.decode(data, allowMalformed: true);
  }

  static Iterable<XmlElement> _descendants(XmlNode node, String localName) {
    return node.descendants
        .whereType<XmlElement>()
        .where((element) => element.name.local == localName);
  }
}

class _ManifestItem {
  const _ManifestItem({
    required this.href,
    required this.mediaType,
    required this.properties,
  });

  final String href;
  final String mediaType;
  final String properties;
}
