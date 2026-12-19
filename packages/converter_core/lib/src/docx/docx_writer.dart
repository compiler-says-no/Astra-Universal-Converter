import 'dart:convert';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../internal/xml_utils.dart';
import '../internal/zip_writer.dart';
import '../models.dart';

/// 生成 WordprocessingML（.docx）。输出为结构化重排：标题、段落、列表、表格、
/// 常用行内样式与内嵌图片，不保留原始页面布局。
class DocxWriter {
  static Uint8List write(DocModel model) {
    final registry = _DocxImageRegistry();
    final documentXml = _documentXml(model, registry);
    final files = <String, List<int>>{
      '[Content_Types].xml': utf8.encode(_contentTypesXml(registry)),
      '_rels/.rels': utf8.encode(_rootRelsXml),
      'word/document.xml': utf8.encode(documentXml),
      'word/styles.xml': utf8.encode(_stylesXml),
      'word/_rels/document.xml.rels': utf8.encode(_documentRelsXml(registry)),
      'docProps/core.xml': utf8.encode(_coreXml(model.title)),
      'docProps/app.xml': utf8.encode(_appXml),
      for (final asset in registry.assets)
        'word/media/${asset.fileName}': asset.data,
    };
    return buildZipFiles(files);
  }

  static String _documentXml(DocModel model, _DocxImageRegistry registry) {
    final buffer = StringBuffer()
      ..write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
      ..write('<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" '
          'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
          'xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" '
          'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
          'xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">')
      ..write('<w:body>');

    if (model.blocks.isEmpty) {
      buffer.write('<w:p/>');
    }

    for (final block in model.blocks) {
      switch (block) {
        case HeadingBlock():
          buffer.write(_paragraphXml(
            block.runs,
            styleId: 'Heading${block.level.clamp(1, 6)}',
            spacingBefore: 240,
            spacingAfter: 120,
            align: block.align,
          ));
        case ParagraphBlock():
          buffer.write(_paragraphXml(
            block.runs,
            quote: block.quote,
            align: block.align,
            firstLineIndentEm: block.indent,
          ));
        case ListBlock():
          for (var i = 0; i < block.items.length; i++) {
            final marker = block.ordered ? '${i + 1}. ' : '• ';
            buffer.write(_paragraphXml(
              [InlineRun(marker), ...block.items[i]],
              indentLeft: 420,
              spacingAfter: 60,
            ));
          }
        case CodeBlock():
          final lines = block.text.split('\n');
          for (final line in lines) {
            buffer.write(_paragraphXml(
              [InlineRun(line, code: true)],
              styleId: 'CodeBlock',
              spacingAfter: 0,
            ));
          }
          buffer.write('<w:p/>');
        case PageBreakBlock():
          buffer.write('<w:p><w:r><w:br w:type="page"/></w:r></w:p>');
        case TableBlock():
          buffer.write(_tableXml(block));
          // Word 要求表格后跟一个段落，避免文档以表格结尾。
          buffer.write('<w:p/>');
        case ImageBlock():
          buffer.write(_imageXml(block, registry));
        case MediaBlock():
          buffer.write(_paragraphXml([
            InlineRun('[${block.description}]', italic: true, color: 0xFF59606F),
          ]));
        case FootnoteBlock():
          buffer.write(_paragraphXml([
            InlineRun('${block.number}. ', bold: true, fontSize: 9),
            ...block.runs.map((run) => run.copyWith(fontSize: run.fontSize ?? 9)),
          ]));
      }
    }

    buffer
      ..write('<w:sectPr>'
          '<w:pgSz w:w="11906" w:h="16838"/>'
          '<w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" '
          'w:header="851" w:footer="992" w:gutter="0"/>'
          '</w:sectPr>')
      ..write('</w:body></w:document>');
    return buffer.toString();
  }

  static String _paragraphXml(
    List<InlineRun> runs, {
    String? styleId,
    bool quote = false,
    int? indentLeft,
    double firstLineIndentEm = 0,
    DocTextAlign? align,
    int spacingBefore = 0,
    int spacingAfter = 120,
  }) {
    final buffer = StringBuffer('<w:p><w:pPr>');
    if (styleId != null) buffer.write('<w:pStyle w:val="$styleId"/>');
    if (quote) buffer.write('<w:ind w:left="420"/>');
    if (indentLeft != null) buffer.write('<w:ind w:left="$indentLeft"/>');
    if (firstLineIndentEm > 0) {
      buffer.write('<w:ind w:firstLine="${(firstLineIndentEm * 240).round()}"/>');
    }
    final alignValue = _alignValue(align);
    if (alignValue != null) buffer.write('<w:jc w:val="$alignValue"/>');
    buffer.write('<w:spacing w:before="$spacingBefore" w:after="$spacingAfter"/>');
    buffer.write('</w:pPr>');

    if (runs.isEmpty) {
      buffer.write('</w:p>');
      return buffer.toString();
    }

    for (final run in runs) {
      buffer.write('<w:r>');
      if (run.hasStyle) {
        buffer.write('<w:rPr>');
        if (run.bold) buffer.write('<w:b/>');
        if (run.italic) buffer.write('<w:i/>');
        if (run.code) {
          buffer.write('<w:rFonts w:ascii="Consolas" w:hAnsi="Consolas"/>');
        }
        if (run.underline) buffer.write('<w:u w:val="single"/>');
        if (run.strike) buffer.write('<w:strike/>');
        if (run.superscript) buffer.write('<w:vertAlign w:val="superscript"/>');
        if (run.subscript) buffer.write('<w:vertAlign w:val="subscript"/>');
        final color = _hexColor(run.color);
        if (color != null) buffer.write('<w:color w:val="$color"/>');
        final highlight = _hexColor(run.highlight);
        if (highlight != null) {
          buffer.write('<w:shd w:val="clear" w:color="auto" w:fill="$highlight"/>');
        }
        if (run.fontSize != null && run.fontSize! > 0) {
          final halfPoints = (run.fontSize! * 1.5).round();
          buffer.write('<w:sz w:val="$halfPoints"/><w:szCs w:val="$halfPoints"/>');
        }
        buffer.write('</w:rPr>');
      }
      final parts = run.text.split('\n');
      for (var i = 0; i < parts.length; i++) {
        if (parts[i].isNotEmpty) {
          buffer.write('<w:t xml:space="preserve">${xmlEscape(parts[i])}</w:t>');
        }
        // 行内换行。
        if (i < parts.length - 1) buffer.write('<w:br/>');
      }
      buffer.write('</w:r>');
    }
    buffer.write('</w:p>');
    return buffer.toString();
  }

  static String _imageXml(ImageBlock block, _DocxImageRegistry registry) {
    final asset = registry.register(block);
    if (asset == null) {
      return _paragraphXml([InlineRun('[图片：${block.description}]')]);
    }
    final extent = _extent(asset, block.width);
    final description = xmlEscape(block.alt.trim().isEmpty ? '图片' : block.alt.trim());
    final buffer = StringBuffer()
      ..write('<w:p><w:pPr><w:jc w:val="center"/>'
          '<w:spacing w:before="120" w:after="120"/></w:pPr>'
          '<w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0">'
          '<wp:extent cx="${extent.$1}" cy="${extent.$2}"/>'
          '<wp:docPr id="${asset.index}" name="图片 ${asset.index}" descr="$description"/>'
          '<a:graphic><a:graphicData '
          'uri="http://schemas.openxmlformats.org/drawingml/2006/picture">'
          '<pic:pic>'
          '<pic:nvPicPr><pic:cNvPr id="${asset.index}" name="${asset.fileName}"/>'
          '<pic:cNvPicPr/></pic:nvPicPr>'
          '<pic:blipFill><a:blip r:embed="${asset.relationshipId}"/>'
          '<a:stretch><a:fillRect/></a:stretch></pic:blipFill>'
          '<pic:spPr><a:xfrm><a:off x="0" y="0"/>'
          '<a:ext cx="${extent.$1}" cy="${extent.$2}"/></a:xfrm>'
          '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>'
          '</pic:pic></a:graphicData></a:graphic>'
          '</wp:inline></w:drawing></w:r></w:p>');
    final caption = block.caption?.trim();
    if (caption != null && caption.isNotEmpty) {
      buffer.write(_paragraphXml(
        [InlineRun(caption, italic: true, fontSize: 10)],
        align: DocTextAlign.center,
        spacingAfter: 160,
      ));
    }
    return buffer.toString();
  }

  static (int, int) _extent(_DocxImageAsset asset, double? widthPx) {
    var width = widthPx != null && widthPx > 0 ? widthPx : asset.pixelWidth.toDouble();
    var height = widthPx != null && widthPx > 0 && asset.pixelWidth > 0
        ? widthPx * asset.pixelHeight / asset.pixelWidth
        : asset.pixelHeight.toDouble();
    if (width <= 0) width = 400;
    if (height <= 0) height = 300;

    const emuPerPixel = 9525.0;
    const maxWidth = 5486400.0; // 6 英寸
    const maxHeight = 6858000.0; // 7.5 英寸
    var widthEmu = width * emuPerPixel;
    var heightEmu = height * emuPerPixel;
    final scale = [
      1.0,
      maxWidth / widthEmu,
      maxHeight / heightEmu,
    ].reduce((a, b) => a < b ? a : b);
    widthEmu *= scale;
    heightEmu *= scale;
    return (widthEmu.round(), heightEmu.round());
  }

  static String _tableXml(TableBlock table) {
    final columns =
        table.rows.fold<int>(0, (max, row) => row.length > max ? row.length : max);
    if (columns == 0) return '';
    final columnWidth = (9360 / columns).floor();

    final buffer = StringBuffer()
      ..write('<w:tbl><w:tblPr>'
          '<w:tblW w:w="0" w:type="auto"/>'
          '<w:tblBorders>'
          '<w:top w:val="single" w:sz="4" w:space="0" w:color="D0D7DE"/>'
          '<w:left w:val="single" w:sz="4" w:space="0" w:color="D0D7DE"/>'
          '<w:bottom w:val="single" w:sz="4" w:space="0" w:color="D0D7DE"/>'
          '<w:right w:val="single" w:sz="4" w:space="0" w:color="D0D7DE"/>'
          '<w:insideH w:val="single" w:sz="4" w:space="0" w:color="D0D7DE"/>'
          '<w:insideV w:val="single" w:sz="4" w:space="0" w:color="D0D7DE"/>'
          '</w:tblBorders>'
          '<w:tblCellMar><w:top w:w="80" w:type="dxa"/>'
          '<w:left w:w="120" w:type="dxa"/><w:bottom w:w="80" w:type="dxa"/>'
          '<w:right w:w="120" w:type="dxa"/></w:tblCellMar>'
          '</w:tblPr><w:tblGrid>');
    for (var i = 0; i < columns; i++) {
      buffer.write('<w:gridCol w:w="$columnWidth"/>');
    }
    buffer.write('</w:tblGrid>');

    for (var r = 0; r < table.rows.length; r++) {
      final isHeader = table.headerRow && r == 0;
      buffer.write('<w:tr>');
      if (isHeader) {
        buffer.write('<w:trPr><w:tblHeader/></w:trPr>');
      }
      final row = table.rows[r];
      for (var c = 0; c < columns; c++) {
        final cell = c < row.length ? row[c] : '';
        buffer.write('<w:tc><w:tcPr><w:tcW w:w="$columnWidth" w:type="dxa"/>');
        if (isHeader) {
          buffer.write('<w:shd w:val="clear" w:color="auto" w:fill="F2F4F7"/>');
        }
        buffer.write('</w:tcPr>');
        buffer.write(_paragraphXml(
          [InlineRun(cell, bold: isHeader)],
          spacingAfter: 0,
        ));
        buffer.write('</w:tc>');
      }
      buffer.write('</w:tr>');
    }
    buffer.write('</w:tbl>');
    return buffer.toString();
  }

  static String? _alignValue(DocTextAlign? align) {
    return switch (align) {
      DocTextAlign.center => 'center',
      DocTextAlign.right => 'right',
      DocTextAlign.justify => 'both',
      DocTextAlign.left => 'left',
      _ => null,
    };
  }

  static String? _hexColor(int? value) =>
      value == null ? null : (value & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();

  static String _coreXml(String title) {
    final now = DateTime.now().toUtc().toIso8601String().split('.').first;
    return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<cp:coreProperties '
        'xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" '
        'xmlns:dcterms="http://purl.org/dc/terms/" '
        'xmlns:dcmitype="http://purl.org/dc/dcmitype/" '
        'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">'
        '<dc:title>${xmlEscape(title)}</dc:title>'
        '<dc:creator>Astra Universal Converter</dc:creator>'
        '<cp:lastModifiedBy>Astra Universal Converter</cp:lastModifiedBy>'
        '<dcterms:created xsi:type="dcterms:W3CDTF">${now}Z</dcterms:created>'
        '<dcterms:modified xsi:type="dcterms:W3CDTF">${now}Z</dcterms:modified>'
        '</cp:coreProperties>';
  }

  static String _contentTypesXml(_DocxImageRegistry registry) {
    final defaults = <String>{for (final asset in registry.assets) asset.extension};
    final buffer = StringBuffer()
      ..write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
          '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
          '<Default Extension="xml" ContentType="application/xml"/>');
    if (defaults.contains('png')) {
      buffer.write('<Default Extension="png" ContentType="image/png"/>');
    }
    if (defaults.contains('jpg')) {
      buffer.write('<Default Extension="jpg" ContentType="image/jpeg"/>');
    }
    if (defaults.contains('gif')) {
      buffer.write('<Default Extension="gif" ContentType="image/gif"/>');
    }
    buffer
      .write('<Override PartName="/word/document.xml" '
          'ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
          '<Override PartName="/word/styles.xml" '
          'ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>'
          '<Override PartName="/docProps/core.xml" '
          'ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>'
          '<Override PartName="/docProps/app.xml" '
          'ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/>'
          '</Types>');
    return buffer.toString();
  }

  static String _documentRelsXml(_DocxImageRegistry registry) {
    final buffer = StringBuffer()
      ..write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
          '<Relationship Id="rId1" '
          'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" '
          'Target="styles.xml"/>');
    for (final asset in registry.assets) {
      buffer.write('<Relationship Id="${asset.relationshipId}" '
          'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" '
          'Target="media/${asset.fileName}"/>');
    }
    buffer.write('</Relationships>');
    return buffer.toString();
  }

  static const String _rootRelsXml =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Id="rId1" '
      'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" '
      'Target="word/document.xml"/>'
      '<Relationship Id="rId2" '
      'Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" '
      'Target="docProps/core.xml"/>'
      '<Relationship Id="rId3" '
      'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" '
      'Target="docProps/app.xml"/>'
      '</Relationships>';

  static const String _appXml =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties">'
      '<Application>Astra Universal Converter</Application>'
      '</Properties>';

  static final String _stylesXml =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
      '<w:docDefaults><w:rPrDefault><w:rPr>'
      '<w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:eastAsia="Microsoft YaHei" w:cs="Calibri"/>'
      '<w:sz w:val="22"/><w:szCs w:val="22"/>'
      '</w:rPr></w:rPrDefault>'
      '<w:pPrDefault><w:pPr><w:spacing w:after="120" w:line="300" w:lineRule="auto"/></w:pPr></w:pPrDefault>'
      '</w:docDefaults>'
      '<w:style w:type="paragraph" w:default="1" w:styleId="Normal">'
      '<w:name w:val="Normal"/><w:qFormat/>'
      '</w:style>'
      '<w:style w:type="paragraph" w:styleId="Title">'
      '<w:name w:val="Title"/><w:basedOn w:val="Normal"/><w:qFormat/>'
      '<w:pPr><w:spacing w:before="240" w:after="240"/></w:pPr>'
      '<w:rPr><w:b/><w:sz w:val="44"/><w:szCs w:val="44"/></w:rPr>'
      '</w:style>'
      '${_headingStyle(1, 32)}${_headingStyle(2, 28)}${_headingStyle(3, 24)}'
      '${_headingStyle(4, 22)}${_headingStyle(5, 22)}${_headingStyle(6, 22)}'
      '<w:style w:type="paragraph" w:styleId="CodeBlock">'
      '<w:name w:val="Code Block"/><w:basedOn w:val="Normal"/>'
      '<w:pPr><w:shd w:val="clear" w:color="auto" w:fill="F6F8FA"/>'
      '<w:spacing w:after="0" w:line="240" w:lineRule="auto"/></w:pPr>'
      '<w:rPr><w:rFonts w:ascii="Consolas" w:hAnsi="Consolas"/><w:sz w:val="19"/></w:rPr>'
      '</w:style>'
      '</w:styles>';

  static String _headingStyle(int level, int halfPoints) {
    return '<w:style w:type="paragraph" w:styleId="Heading$level">'
        '<w:name w:val="heading $level"/><w:basedOn w:val="Normal"/>'
        '<w:next w:val="Normal"/><w:qFormat/>'
        '<w:pPr><w:keepNext/><w:spacing w:before="240" w:after="120"/>'
        '<w:outlineLvl w:val="${level - 1}"/></w:pPr>'
        '<w:rPr><w:b/><w:color w:val="1F2937"/>'
        '<w:sz w:val="$halfPoints"/><w:szCs w:val="$halfPoints"/></w:rPr>'
        '</w:style>';
  }
}

class _DocxImageAsset {
  _DocxImageAsset({
    required this.index,
    required this.relationshipId,
    required this.fileName,
    required this.extension,
    required this.data,
    required this.pixelWidth,
    required this.pixelHeight,
  });

  final int index;
  final String relationshipId;
  final String fileName;
  final String extension;
  final List<int> data;
  final int pixelWidth;
  final int pixelHeight;
}

class _DocxImageRegistry {
  final List<_DocxImageAsset> assets = [];
  final Map<String, _DocxImageAsset> _byKey = {};

  _DocxImageAsset? register(ImageBlock block) {
    if (block.data.isEmpty) return null;
    final prepared = _prepare(block.data);
    if (prepared == null) return null;

    final key = _signature(prepared.data);
    final existing = _byKey[key];
    if (existing != null) return existing;

    final index = assets.length + 1;
    final asset = _DocxImageAsset(
      index: index,
      relationshipId: 'rIdImg$index',
      fileName: 'image$index.${prepared.extension}',
      extension: prepared.extension,
      data: prepared.data,
      pixelWidth: prepared.width,
      pixelHeight: prepared.height,
    );
    assets.add(asset);
    _byKey[key] = asset;
    return asset;
  }

  static _PreparedImage? _prepare(Uint8List data) {
    final mime = _sniff(data);

    if (mime == 'image/png') {
      final decoded = _safeDecode(data);
      return _PreparedImage(data, 'png', decoded?.width ?? 0, decoded?.height ?? 0);
    }
    if (mime == 'image/jpeg') {
      final decoded = _safeDecode(data);
      return _PreparedImage(data, 'jpg', decoded?.width ?? 0, decoded?.height ?? 0);
    }
    if (mime == 'image/gif') {
      final decoded = _safeDecode(data);
      return _PreparedImage(data, 'gif', decoded?.width ?? 0, decoded?.height ?? 0);
    }

    // WebP / BMP / TIFF 及未识别格式统一转 PNG。
    final decoded = _safeDecode(data);
    if (decoded == null) return null;
    return _PreparedImage(
      Uint8List.fromList(img.encodePng(decoded)),
      'png',
      decoded.width,
      decoded.height,
    );
  }

  static img.Image? _safeDecode(Uint8List data) {
    try {
      return img.decodeImage(data);
    } catch (_) {
      return null;
    }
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
    return null;
  }

  static String _signature(Uint8List data) {
    final head = data.take(48).toList();
    final tail = data.length > 48 ? data.skip(data.length - 16).toList() : const <int>[];
    return '${data.length}:${base64Encode(head)}:${base64Encode(tail)}';
  }
}

class _PreparedImage {
  _PreparedImage(this.data, this.extension, this.width, this.height);

  final Uint8List data;
  final String extension;
  final int width;
  final int height;
}
