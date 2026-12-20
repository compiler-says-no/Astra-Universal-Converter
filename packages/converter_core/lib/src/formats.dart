import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// v1 支持的文件格式。枚举名与文件扩展名一致，便于映射。
enum FileFormat {
  txt('txt', '纯文本'),
  md('md', 'Markdown'),
  html('html', 'HTML 网页'),
  csv('csv', 'CSV 表格'),
  xlsx('xlsx', 'Excel 工作簿'),
  docx('docx', 'Word 文档'),
  pptx('pptx', 'PowerPoint 演示文稿'),
  pdf('pdf', 'PDF 文档'),
  epub('epub', 'EPUB 电子书'),
  srt('srt', 'SRT 字幕'),
  vtt('vtt', 'WebVTT 字幕'),
  ass('ass', 'ASS 字幕'),
  png('png', 'PNG 图片'),
  jpg('jpg', 'JPEG 图片'),
  gif('gif', 'GIF 图片'),
  webp('webp', 'WebP 图片'),
  heic('heic', 'HEIC 图片'),
  avif('avif', 'AVIF 图片'),
  json('json', 'JSON 数据'),
  yaml('yaml', 'YAML 数据'),
  toml('toml', 'TOML 配置'),
  xml('xml', 'XML 数据'),
  geojson('geojson', 'GeoJSON 地理数据'),
  kml('kml', 'KML 地理数据'),
  gpx('gpx', 'GPX 轨迹'),
  stl('stl', 'STL 3D 模型'),
  obj('obj', 'OBJ 3D 模型'),
  glb('glb', 'GLB 3D 模型'),
  zip('zip', 'ZIP 压缩包');

  const FileFormat(this.extension, this.label);

  final String extension;

  /// 面向用户的中文名称。
  final String label;

  bool get isImage =>
      this == FileFormat.png ||
      this == FileFormat.jpg ||
      this == FileFormat.gif ||
      this == FileFormat.webp ||
      this == FileFormat.heic ||
      this == FileFormat.avif;

  bool get isSubtitle =>
      this == FileFormat.srt ||
      this == FileFormat.vtt ||
      this == FileFormat.ass;

  /// 结构化数据格式（JSON / YAML / TOML / XML）。
  bool get isStructured =>
      this == FileFormat.json ||
      this == FileFormat.yaml ||
      this == FileFormat.toml ||
      this == FileFormat.xml;

  /// 地理矢量格式（GeoJSON / KML / GPX）。
  bool get isGeo =>
      this == FileFormat.geojson ||
      this == FileFormat.kml ||
      this == FileFormat.gpx;

  /// 3D 网格格式（STL / OBJ / GLB）。
  bool get isMesh =>
      this == FileFormat.stl ||
      this == FileFormat.obj ||
      this == FileFormat.glb;

  /// 该格式在 v1 中可以直接转换到的目标格式。
  List<FileFormat> get supportedTargets => supportedTargetsOf[this] ?? const [];

  bool canConvertTo(FileFormat target) => supportedTargets.contains(target);

  static FileFormat? fromExtension(String extensionOrFileName) {
    var ext = extensionOrFileName.trim().toLowerCase();
    final dot = ext.lastIndexOf('.');
    if (dot >= 0) ext = ext.substring(dot + 1);
    if (ext == 'markdown') ext = 'md';
    if (ext == 'htm' || ext == 'xhtml') ext = 'html';
    if (ext == 'text') ext = 'txt';
    if (ext == 'jpeg' || ext == 'jpe') ext = 'jpg';
    if (ext == 'heif') ext = 'heic';
    if (ext == 'yml') ext = 'yaml';
    for (final format in FileFormat.values) {
      if (format.extension == ext) return format;
    }
    return null;
  }

  /// 优先按扩展名识别；扩展名缺失时按文件头兜底。
  static FileFormat? detect(String fileName, Uint8List bytes) {
    final byName = fromExtension(fileName);
    if (byName != null) return byName;

    if (bytes.length >= 5 &&
        bytes[0] == 0x25 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x44 &&
        bytes[3] == 0x46) {
      return FileFormat.pdf;
    }

    // 图片魔数。
    if (bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return FileFormat.png;
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return FileFormat.jpg;
    }
    if (bytes.length >= 6 &&
        utf8
            .decode(bytes.sublist(0, 6), allowMalformed: true)
            .startsWith('GIF8')) {
      return FileFormat.gif;
    }
    if (bytes.length >= 12 &&
        utf8.decode(bytes.sublist(0, 4), allowMalformed: true) == 'RIFF' &&
        utf8.decode(bytes.sublist(8, 12), allowMalformed: true) == 'WEBP') {
      return FileFormat.webp;
    }
    // ISO BMFF：通过 ftyp brand 区分 HEIC / AVIF。
    if (bytes.length >= 12 &&
        utf8.decode(bytes.sublist(4, 8), allowMalformed: true) == 'ftyp') {
      final brand = utf8.decode(bytes.sublist(8, 12), allowMalformed: true);
      if (brand == 'avif' || brand == 'avis') return FileFormat.avif;
      if (const {'heic', 'heix', 'heim', 'heis', 'hevc', 'hevx', 'mif1', 'msf1'}
          .contains(brand)) {
        return FileFormat.heic;
      }
    }

    final head = bytes.length > 65536 ? bytes.sublist(0, 65536) : bytes;
    final sample = utf8
        .decode(head, allowMalformed: true)
        .trimLeft()
        .toLowerCase();
    if (sample.startsWith('<!doctype html') || sample.startsWith('<html')) {
      return FileFormat.html;
    }

    // ZIP 容器：通过内部目录判断 Office 类型。
    if (bytes.length > 4 && bytes[0] == 0x50 && bytes[1] == 0x4b) {
      try {
        final archive = ZipDecoder().decodeBytes(bytes);
        final names = archive.files.map((f) => f.name.toLowerCase()).toList();
        if (names.contains('mimetype')) {
          final mime = utf8
              .decode(
                archive.files
                    .firstWhere((f) => f.name.toLowerCase() == 'mimetype')
                    .content,
                allowMalformed: true,
              )
              .trim();
          if (mime == 'application/epub+zip') return FileFormat.epub;
        }
        if (names.any((n) => n.startsWith('word/'))) return FileFormat.docx;
        if (names.any((n) => n.startsWith('xl/'))) return FileFormat.xlsx;
        if (names.any((n) => n.startsWith('ppt/'))) return FileFormat.pptx;
        return FileFormat.zip;
      } catch (_) {
        // 损坏的 ZIP，继续按文本判断。
      }
    }
    if (bytes.length >= 4 &&
        utf8.decode(bytes.sublist(0, 4), allowMalformed: true) == 'glTF') {
      return FileFormat.glb;
    }
    return null;
  }
}

const List<FileFormat> _structuredTargets = [
  FileFormat.json,
  FileFormat.yaml,
  FileFormat.toml,
  FileFormat.xml,
];

const List<FileFormat> _docTargets = [
  FileFormat.txt,
  FileFormat.md,
  FileFormat.html,
  FileFormat.docx,
  FileFormat.epub,
  FileFormat.pdf,
  FileFormat.pptx,
];

const Map<FileFormat, List<FileFormat>> supportedTargetsOf = {
  FileFormat.txt: [
    FileFormat.md,
    FileFormat.html,
    FileFormat.csv,
    FileFormat.docx,
    FileFormat.epub,
    FileFormat.pdf,
    FileFormat.pptx,
    ..._structuredTargets,
    FileFormat.zip,
  ],
  FileFormat.md: [
    FileFormat.txt,
    FileFormat.html,
    FileFormat.docx,
    FileFormat.epub,
    FileFormat.pdf,
    FileFormat.pptx,
    ..._structuredTargets,
    FileFormat.zip,
  ],
  FileFormat.html: [
    FileFormat.txt,
    FileFormat.md,
    FileFormat.docx,
    FileFormat.epub,
    FileFormat.pdf,
    FileFormat.pptx,
    ..._structuredTargets,
    FileFormat.zip,
  ],
  FileFormat.csv: [
    FileFormat.xlsx,
    FileFormat.html,
    FileFormat.txt,
    FileFormat.docx,
    FileFormat.pdf,
    FileFormat.pptx,
    ..._structuredTargets,
    FileFormat.zip,
  ],
  FileFormat.xlsx: [
    FileFormat.csv,
    FileFormat.html,
    FileFormat.txt,
    FileFormat.pdf,
    FileFormat.pptx,
    ..._structuredTargets,
    FileFormat.zip,
  ],
  FileFormat.docx: [
    FileFormat.txt,
    FileFormat.md,
    FileFormat.html,
    FileFormat.epub,
    FileFormat.pdf,
    FileFormat.pptx,
    ..._structuredTargets,
    FileFormat.zip,
  ],
  FileFormat.pptx: [
    FileFormat.txt,
    FileFormat.md,
    FileFormat.html,
    FileFormat.pdf,
    ..._structuredTargets,
    FileFormat.zip,
  ],
  FileFormat.pdf: [
    FileFormat.txt,
    FileFormat.md,
    FileFormat.html,
    FileFormat.docx,
    FileFormat.pptx,
    ..._structuredTargets,
    FileFormat.zip,
  ],
  FileFormat.epub: [
    FileFormat.txt,
    FileFormat.md,
    FileFormat.html,
    FileFormat.docx,
    FileFormat.pdf,
    FileFormat.pptx,
    ..._structuredTargets,
    FileFormat.zip,
  ],
  FileFormat.srt: [FileFormat.vtt, FileFormat.ass, FileFormat.txt, FileFormat.zip],
  FileFormat.vtt: [FileFormat.srt, FileFormat.ass, FileFormat.txt, FileFormat.zip],
  FileFormat.ass: [FileFormat.srt, FileFormat.vtt, FileFormat.txt, FileFormat.zip],
  FileFormat.png: [
    FileFormat.jpg,
    FileFormat.webp,
    FileFormat.gif,
    FileFormat.pdf,
    FileFormat.zip,
  ],
  FileFormat.jpg: [
    FileFormat.png,
    FileFormat.webp,
    FileFormat.gif,
    FileFormat.pdf,
    FileFormat.zip,
  ],
  FileFormat.gif: [
    FileFormat.png,
    FileFormat.jpg,
    FileFormat.webp,
    FileFormat.pdf,
    FileFormat.zip,
  ],
  FileFormat.webp: [
    FileFormat.png,
    FileFormat.jpg,
    FileFormat.gif,
    FileFormat.pdf,
    FileFormat.zip,
  ],
  FileFormat.heic: [
    FileFormat.png,
    FileFormat.jpg,
    FileFormat.webp,
    FileFormat.gif,
    FileFormat.pdf,
    FileFormat.zip,
  ],
  FileFormat.avif: [
    FileFormat.png,
    FileFormat.jpg,
    FileFormat.webp,
    FileFormat.gif,
    FileFormat.pdf,
    FileFormat.zip,
  ],
  FileFormat.json: [
    FileFormat.yaml,
    FileFormat.toml,
    FileFormat.xml,
    ..._docTargets,
    FileFormat.csv,
    FileFormat.xlsx,
    FileFormat.zip,
  ],
  FileFormat.yaml: [
    FileFormat.json,
    FileFormat.toml,
    FileFormat.xml,
    ..._docTargets,
    FileFormat.csv,
    FileFormat.xlsx,
    FileFormat.zip,
  ],
  FileFormat.toml: [
    FileFormat.json,
    FileFormat.yaml,
    FileFormat.xml,
    ..._docTargets,
    FileFormat.csv,
    FileFormat.xlsx,
    FileFormat.zip,
  ],
  FileFormat.xml: [
    FileFormat.json,
    FileFormat.yaml,
    FileFormat.toml,
    ..._docTargets,
    FileFormat.csv,
    FileFormat.xlsx,
    FileFormat.zip,
  ],
  FileFormat.geojson: [
    FileFormat.kml,
    FileFormat.gpx,
    FileFormat.csv,
    FileFormat.xlsx,
    FileFormat.json,
  ],
  FileFormat.kml: [
    FileFormat.geojson,
    FileFormat.gpx,
    FileFormat.csv,
    FileFormat.xlsx,
    FileFormat.json,
  ],
  FileFormat.gpx: [
    FileFormat.geojson,
    FileFormat.kml,
    FileFormat.csv,
    FileFormat.xlsx,
    FileFormat.json,
  ],
  FileFormat.stl: [FileFormat.obj, FileFormat.glb],
  FileFormat.obj: [FileFormat.stl, FileFormat.glb],
  FileFormat.glb: [FileFormat.stl, FileFormat.obj],
  FileFormat.zip: [],
};
