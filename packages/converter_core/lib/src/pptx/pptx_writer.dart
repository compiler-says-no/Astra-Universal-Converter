import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../internal/xml_utils.dart';
import '../internal/zip_writer.dart';
import '../models.dart';

/// 生成基础 PowerPoint（.pptx）。
///
/// 采用 16:9 空白版式，按标题层级分页，正文使用文本框，表格使用 DrawingML 表格。
/// 不保留原文件的图片、图表、动画、母版与精确版面；图片/音视频降级为占位文字。
class PptxWriter {
  static const int _slideWidth = 12192000;
  static const int _slideHeight = 6858000;
  static const int _marginX = 609600;
  static const int _bodyLimit = 4900000;
  static const int _bodyWidth = 10972800;

  static Uint8List write(DocModel model) {
    final slides = _paginate(model);
    final files = <String, List<int>>{
      '[Content_Types].xml': utf8.encode(_contentTypesXml(slides.length)),
      '_rels/.rels': utf8.encode(_rootRelsXml),
      'docProps/core.xml': utf8.encode(_coreXml(model.title)),
      'docProps/app.xml': utf8.encode(_appXml(slides.length)),
      'ppt/presentation.xml': utf8.encode(_presentationXml(slides.length)),
      'ppt/_rels/presentation.xml.rels': utf8.encode(
        _presentationRelsXml(slides.length),
      ),
      'ppt/slideMasters/slideMaster1.xml': utf8.encode(_slideMasterXml),
      'ppt/slideMasters/_rels/slideMaster1.xml.rels': utf8.encode(
        _slideMasterRelsXml,
      ),
      'ppt/slideLayouts/slideLayout1.xml': utf8.encode(_slideLayoutXml),
      'ppt/slideLayouts/_rels/slideLayout1.xml.rels': utf8.encode(
        _slideLayoutRelsXml,
      ),
      'ppt/theme/theme1.xml': utf8.encode(_themeXml),
    };

    for (var i = 0; i < slides.length; i++) {
      files['ppt/slides/slide${i + 1}.xml'] = utf8.encode(_slideXml(slides[i]));
      files['ppt/slides/_rels/slide${i + 1}.xml.rels'] = utf8.encode(
        _slideRelsXml,
      );
    }
    return buildZipFiles(files);
  }

  // ---------------------------------------------------------------------------
  // 分页
  // ---------------------------------------------------------------------------

  static List<_Slide> _paginate(DocModel model) {
    final paginator = _Paginator();
    final title = model.title.trim();
    final openingHeading =
        model.blocks.isNotEmpty &&
        model.blocks.first is HeadingBlock &&
        (model.blocks.first as HeadingBlock).level <= 2;

    if (!openingHeading && title.isNotEmpty) {
      paginator.addTitleSlide(title);
    }
    final fallbackTitle = paginator.slides.isNotEmpty
        ? '正文'
        : (title.isEmpty ? '演示文稿' : title);

    for (final block in model.blocks) {
      switch (block) {
        case HeadingBlock(:final level, :final runs):
          final text = runsToPlainText(runs).trim();
          if (text.isEmpty) continue;
          if (level <= 2) {
            paginator.start(text);
          } else {
            paginator.addText(
              _TextItem([InlineRun(text, bold: true)], fontSize: 2000),
              fallbackTitle: fallbackTitle,
            );
          }
        case ParagraphBlock(:final runs, :final quote, :final align):
          final text = runsToPlainText(runs).trim();
          if (text.isEmpty) continue;
          paginator.addText(
            _TextItem(
              runs,
              align: align,
              quote: quote,
              fontSize: quote ? 1600 : 1800,
            ),
            fallbackTitle: fallbackTitle,
          );
        case ListBlock(:final ordered, :final items):
          for (var i = 0; i < items.length; i++) {
            final text = runsToPlainText(items[i]).trim();
            if (text.isEmpty) continue;
            if (ordered) {
              paginator.addText(
                _TextItem([InlineRun('${i + 1}. '), ...items[i]], level: 0),
                fallbackTitle: fallbackTitle,
              );
            } else {
              paginator.addText(
                _TextItem(items[i], bullet: true),
                fallbackTitle: fallbackTitle,
              );
            }
          }
        case TableBlock(:final rows, :final headerRow):
          paginator.addTable(rows, headerRow: headerRow, fallbackTitle: '表格');
        case CodeBlock(:final text):
          paginator.addCode(text, fallbackTitle: fallbackTitle);
        case ImageBlock(:final alt, :final caption):
          final label = alt.trim().isNotEmpty
              ? alt.trim()
              : (caption?.trim().isNotEmpty == true ? caption!.trim() : '图片');
          paginator.addText(
            _TextItem(
              [InlineRun('[图片：$label]')],
              italic: true,
              color: '6B7280',
            ),
            fallbackTitle: fallbackTitle,
          );
        case PageBreakBlock():
          paginator.start(fallbackTitle);
        case MediaBlock(:final kind, :final title):
          final label = kind == MediaKind.audio ? '音频' : '视频';
          final name = title.trim();
          paginator.addText(
            _TextItem(
              [InlineRun(name.isEmpty ? '[$label]' : '[$label：$name]')],
              italic: true,
              color: '6B7280',
            ),
            fallbackTitle: fallbackTitle,
          );
        case FootnoteBlock(:final number, :final runs):
          paginator.addText(
            _TextItem(
              [InlineRun('$number. ', bold: true), ...runs],
              fontSize: 1100,
              color: '6B7280',
            ),
            fallbackTitle: fallbackTitle,
          );
      }
    }

    if (paginator.slides.isEmpty) {
      paginator.addTitleSlide(title.isEmpty ? '演示文稿' : title);
    }
    return paginator.slides;
  }

  // ---------------------------------------------------------------------------
  // 幻灯片 XML
  // ---------------------------------------------------------------------------

  static String _slideXml(_Slide slide) {
    final buffer = StringBuffer()
      ..write(_xmlHeader)
      ..write(
        '<p:sld xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
        'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">',
      )
      ..write(
        '<p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val="FFFFFF"/>'
        '</a:solidFill><a:effectLst/></p:bgPr></p:bg><p:spTree>',
      )
      ..write(_groupShapeXml);

    var nextId = 2;
    if (slide.title.isNotEmpty) {
      final titleSize = slide.title.length > 32
          ? 2400
          : (slide.title.length > 22 ? 3000 : (slide.titleSlide ? 4000 : 3200));
      if (slide.titleSlide) {
        buffer.write(
          _textBoxXml(
            id: nextId++,
            name: '标题',
            x: 1200000,
            y: 2200000,
            width: 9792000,
            height: 1360000,
            runs: [InlineRun(slide.title, bold: true)],
            fontSize: titleSize,
            color: '1F2937',
            align: DocTextAlign.center,
            anchor: 'ctr',
          ),
        );
        buffer.write(
          _rectXml(
            id: nextId++,
            name: '装饰线',
            x: 5096000,
            y: 3800000,
            width: 2000000,
            height: 60000,
            color: '2563EB',
          ),
        );
      } else {
        buffer.write(
          _textBoxXml(
            id: nextId++,
            name: '标题',
            x: _marginX,
            y: 360000,
            width: _bodyWidth,
            height: 780000,
            runs: [InlineRun(slide.title, bold: true)],
            fontSize: titleSize,
            color: '1F2937',
            anchor: 'b',
          ),
        );
        buffer.write(
          _rectXml(
            id: nextId++,
            name: '装饰线',
            x: _marginX,
            y: 1180000,
            width: 1100000,
            height: 45000,
            color: '2563EB',
          ),
        );
      }
    }

    var y = slide.title.isEmpty ? 500000 : 1420000;
    for (final item in slide.items) {
      switch (item) {
        case _TextItem():
          buffer.write(
            _textBoxXml(
              id: nextId++,
              name: '文本',
              x: _marginX,
              y: y,
              width: _bodyWidth,
              height: item.height - 20000,
              runs: item.runs,
              fontSize: item.fontSize,
              bold: item.bold,
              italic: item.italic,
              color: item.color,
              align: item.align,
              bullet: item.bullet,
              level: item.level,
              code: item.code,
              quote: item.quote,
              spaceAfter: item.spaceAfter,
            ),
          );
        case _TableItem():
          buffer.write(
            _tableXml(item, id: nextId++, x: _marginX, y: y, width: _bodyWidth),
          );
      }
      y += item.height;
    }

    buffer
      ..write('</p:spTree></p:cSld>')
      ..write('<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>')
      ..write('</p:sld>');
    return buffer.toString();
  }

  static String _textBoxXml({
    required int id,
    required String name,
    required int x,
    required int y,
    required int width,
    required int height,
    required List<InlineRun> runs,
    required int fontSize,
    bool bold = false,
    bool italic = false,
    String? color,
    DocTextAlign? align,
    bool bullet = false,
    int level = 0,
    bool code = false,
    bool quote = false,
    String anchor = 't',
    int spaceAfter = 600,
  }) {
    final body = _paragraphXml(
      runs,
      fontSize: fontSize,
      bold: bold,
      italic: italic,
      color: color,
      align: align,
      bullet: bullet,
      level: level,
      code: code,
      quote: quote,
      spaceAfter: spaceAfter,
    );
    return '<p:sp><p:nvSpPr>'
        '<p:cNvPr id="$id" name="$name"/>'
        '<p:cNvSpPr txBox="1"/><p:nvPr/>'
        '</p:nvSpPr><p:spPr>'
        '<a:xfrm><a:off x="$x" y="$y"/><a:ext cx="$width" cy="$height"/></a:xfrm>'
        '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom>'
        '<a:noFill/><a:ln><a:noFill/></a:ln>'
        '</p:spPr><p:txBody>'
        '<a:bodyPr wrap="square" lIns="0" tIns="0" rIns="0" bIns="0" anchor="$anchor"/>'
        '<a:lstStyle/>$body'
        '</p:txBody></p:sp>';
  }

  static String _rectXml({
    required int id,
    required String name,
    required int x,
    required int y,
    required int width,
    required int height,
    required String color,
  }) {
    return '<p:sp><p:nvSpPr>'
        '<p:cNvPr id="$id" name="$name"/><p:cNvSpPr/><p:nvPr/>'
        '</p:nvSpPr><p:spPr>'
        '<a:xfrm><a:off x="$x" y="$y"/><a:ext cx="$width" cy="$height"/></a:xfrm>'
        '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom>'
        '<a:solidFill><a:srgbClr val="$color"/></a:solidFill>'
        '<a:ln><a:noFill/></a:ln>'
        '</p:spPr></p:sp>';
  }

  static String _paragraphXml(
    List<InlineRun> runs, {
    required int fontSize,
    bool bold = false,
    bool italic = false,
    String? color,
    DocTextAlign? align,
    bool bullet = false,
    int level = 0,
    bool code = false,
    bool quote = false,
    int spaceAfter = 600,
  }) {
    final pPr = StringBuffer('<a:pPr');
    if (align != null) pPr.write(' algn="${_alignValue(align)}"');
    if (bullet) {
      pPr.write(' marL="${342900 + level * 342900}" indent="-342900"');
    } else if (level > 0) {
      pPr.write(' marL="${342900 * level}"');
    }
    pPr.write('>');
    pPr.write('<a:lnSpc><a:spcPct val="110000"/></a:lnSpc>');
    if (spaceAfter > 0) {
      pPr.write('<a:spcAft><a:spcPts val="$spaceAfter"/></a:spcAft>');
    }
    if (bullet) {
      pPr.write('<a:buFont typeface="Arial"/><a:buChar char="•"/>');
    } else {
      pPr.write('<a:buNone/>');
    }
    pPr.write('</a:pPr>');

    final runsXml = runs
        .map(
          (run) => _runXml(
            run,
            defaultSize: fontSize,
            defaultBold: bold,
            defaultItalic: italic || quote,
            defaultColor: color ?? (quote ? '6B7280' : null),
            code: code,
          ),
        )
        .join();
    if (runsXml.isEmpty) {
      return '<a:p>$pPr'
          '<a:endParaRPr lang="zh-CN" altLang="en-US" sz="$fontSize"/>'
          '</a:p>';
    }
    return '<a:p>$pPr$runsXml</a:p>';
  }

  static String _runXml(
    InlineRun run, {
    required int defaultSize,
    bool defaultBold = false,
    bool defaultItalic = false,
    String? defaultColor,
    bool code = false,
  }) {
    var text = run.text;
    if (run.footnoteRef != null && !text.contains('[${run.footnoteRef}]')) {
      text = '$text[${run.footnoteRef}]';
    }
    if (text.isEmpty) return '';

    final size = _runSize(run, defaultSize);
    final isBold = run.bold || defaultBold;
    final isItalic = run.italic || defaultItalic;
    final isCode = code || run.code;
    final font = isCode ? 'Consolas' : 'Arial';
    final parts = text.split('\n');
    final buffer = StringBuffer();

    for (var i = 0; i < parts.length; i++) {
      if (parts[i].isNotEmpty) {
        buffer.write('<a:r><a:rPr lang="zh-CN" altLang="en-US" sz="$size"');
        if (isBold) buffer.write(' b="1"');
        if (isItalic) buffer.write(' i="1"');
        if (run.underline) buffer.write(' u="sng"');
        if (run.strike) buffer.write(' strike="sngStrike"');
        if (run.superscript || run.footnoteRef != null) {
          buffer.write(' baseline="30000"');
        } else if (run.subscript) {
          buffer.write(' baseline="-25000"');
        }
        buffer.write('>');
        final color = _hexColor(run.color) ?? defaultColor;
        if (color != null) {
          buffer.write('<a:solidFill><a:srgbClr val="$color"/></a:solidFill>');
        }
        final highlight = _hexColor(run.highlight);
        if (highlight != null) {
          buffer.write(
            '<a:highlight><a:srgbClr val="$highlight"/></a:highlight>',
          );
        }
        buffer.write(
          '<a:latin typeface="$font"/>'
          '<a:ea typeface="Microsoft YaHei"/>'
          '<a:cs typeface="$font"/>'
          '</a:rPr><a:t>${xmlEscape(parts[i])}</a:t></a:r>',
        );
      }
      if (i < parts.length - 1) buffer.write('<a:br/>');
    }
    return buffer.toString();
  }

  static String _tableXml(
    _TableItem item, {
    required int id,
    required int x,
    required int y,
    required int width,
  }) {
    final rows = item.rows;
    if (rows.isEmpty) return '';
    final columns = rows.fold<int>(
      0,
      (max, row) => row.length > max ? row.length : max,
    );
    if (columns == 0) return '';
    final columnWidth = width ~/ columns;
    const rowHeight = 360000;
    final height = rows.length * rowHeight;

    final buffer = StringBuffer()
      ..write(
        '<p:graphicFrame><p:nvGraphicFramePr>'
        '<p:cNvPr id="$id" name="表格 $id"/>'
        '<p:cNvGraphicFramePr><a:graphicFrameLocks noGrp="1"/></p:cNvGraphicFramePr>'
        '<p:nvPr/></p:nvGraphicFramePr>'
        '<p:xfrm><a:off x="$x" y="$y"/><a:ext cx="$width" cy="$height"/></p:xfrm>'
        '<a:graphic><a:graphicData '
        'uri="http://schemas.openxmlformats.org/drawingml/2006/table">'
        '<a:tbl><a:tblPr firstRow="1" bandRow="1"/><a:tblGrid>',
      );
    for (var c = 0; c < columns; c++) {
      buffer.write('<a:gridCol w="$columnWidth"/>');
    }
    buffer.write('</a:tblGrid>');

    for (var r = 0; r < rows.length; r++) {
      final header = item.headerRow && r == 0;
      buffer.write('<a:tr h="$rowHeight">');
      for (var c = 0; c < columns; c++) {
        final text = c < rows[r].length ? rows[r][c].trim() : '';
        buffer.write('<a:tc><a:txBody><a:bodyPr/><a:lstStyle/>');
        if (text.isEmpty) {
          buffer.write('<a:p/>');
        } else {
          buffer.write(
            _paragraphXml(
              [InlineRun(text, bold: header)],
              fontSize: 1400,
              spaceAfter: 0,
            ),
          );
        }
        buffer.write(
          '</a:txBody><a:tcPr marL="91440" marR="91440" '
          'marT="45720" marB="45720" anchor="ctr">',
        );
        for (final side in const ['lnL', 'lnR', 'lnT', 'lnB']) {
          buffer.write(
            '<a:$side w="6350" cap="flat" cmpd="sng" algn="ctr">'
            '<a:solidFill><a:srgbClr val="D0D7DE"/></a:solidFill>'
            '<a:prstDash val="solid"/></a:$side>',
          );
        }
        buffer.write(
          '<a:solidFill><a:srgbClr val="${header ? 'E8F0FE' : 'FFFFFF'}"/>'
          '</a:solidFill></a:tcPr></a:tc>',
        );
      }
      buffer.write('</a:tr>');
    }

    buffer.write('</a:tbl></a:graphicData></a:graphic></p:graphicFrame>');
    return buffer.toString();
  }

  // ---------------------------------------------------------------------------
  // 包结构
  // ---------------------------------------------------------------------------

  static String _contentTypesXml(int slideCount) {
    final slides = StringBuffer();
    for (var i = 1; i <= slideCount; i++) {
      slides.write(
        '<Override PartName="/ppt/slides/slide$i.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>',
      );
    }
    return '$_xmlHeader'
        '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/ppt/presentation.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml"/>'
        '<Override PartName="/ppt/slideMasters/slideMaster1.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml"/>'
        '<Override PartName="/ppt/slideLayouts/slideLayout1.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml"/>'
        '<Override PartName="/ppt/theme/theme1.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.theme+xml"/>'
        '<Override PartName="/docProps/core.xml" '
        'ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>'
        '<Override PartName="/docProps/app.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/>'
        '$slides</Types>';
  }

  static String _presentationXml(int slideCount) {
    final slideIds = StringBuffer();
    for (var i = 0; i < slideCount; i++) {
      slideIds.write('<p:sldId id="${256 + i}" r:id="rId${i + 2}"/>');
    }
    return '$_xmlHeader'
        '<p:presentation xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
        'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">'
        '<p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="rId1"/></p:sldMasterIdLst>'
        '<p:sldIdLst>$slideIds</p:sldIdLst>'
        '<p:sldSz cx="$_slideWidth" cy="$_slideHeight" type="screen16x9"/>'
        '<p:notesSz cx="6858000" cy="9144000"/>'
        '</p:presentation>';
  }

  static String _presentationRelsXml(int slideCount) {
    final buffer = StringBuffer()
      ..write(
        '$_xmlHeader<Relationships '
        'xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" '
        'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" '
        'Target="slideMasters/slideMaster1.xml"/>',
      );
    for (var i = 0; i < slideCount; i++) {
      buffer.write(
        '<Relationship Id="rId${i + 2}" '
        'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" '
        'Target="slides/slide${i + 1}.xml"/>',
      );
    }
    buffer.write(
      '<Relationship Id="rId${slideCount + 2}" '
      'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" '
      'Target="theme/theme1.xml"/>'
      '</Relationships>',
    );
    return buffer.toString();
  }

  static final String _slideMasterXml =
      '$_xmlHeader'
      '<p:sldMaster xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
      'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
      'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main">'
      '<p:cSld name="Astra Universal Converter"><p:spTree>$_groupShapeXml</p:spTree></p:cSld>'
      '<p:clrMap bg1="lt1" tx1="dk1" bg2="lt2" tx2="dk2" '
      'accent1="accent1" accent2="accent2" accent3="accent3" '
      'accent4="accent4" accent5="accent5" accent6="accent6" '
      'hlink="hlink" folHlink="folHlink"/>'
      '<p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="rId1"/></p:sldLayoutIdLst>'
      '$_textStylesXml'
      '</p:sldMaster>';

  static final String _textStylesXml = () {
    final title =
        '<p:titleStyle>'
        '<a:lvl1pPr algn="l" defTabSz="914400" rtl="0" eaLnBrk="1" '
        'latinLnBrk="0" hangingPunct="1"><a:defRPr sz="3200" kern="1200">'
        '<a:solidFill><a:schemeClr val="tx1"/></a:solidFill>'
        '<a:latin typeface="+mj-lt"/><a:ea typeface="+mj-ea"/>'
        '<a:cs typeface="+mj-cs"/></a:defRPr></a:lvl1pPr>'
        '</p:titleStyle>';

    String levels() {
      final buffer = StringBuffer();
      for (var level = 1; level <= 9; level++) {
        final size = math.max(1000, 2400 - (level - 1) * 200).toInt();
        buffer.write(
          '<a:lvl${level}pPr marL="${(level - 1) * 342900}" '
          'indent="${level == 1 ? 0 : -342900}" algn="l" defTabSz="914400" '
          'rtl="0" eaLnBrk="1" latinLnBrk="0" hangingPunct="1">'
          '<a:defRPr sz="$size" kern="1200">'
          '<a:solidFill><a:schemeClr val="tx1"/></a:solidFill>'
          '<a:latin typeface="+mn-lt"/><a:ea typeface="+mn-ea"/>'
          '<a:cs typeface="+mn-cs"/></a:defRPr></a:lvl${level}pPr>',
        );
      }
      return buffer.toString();
    }

    return '<p:txStyles>$title'
        '<p:bodyStyle>${levels()}</p:bodyStyle>'
        '<p:otherStyle>${levels()}</p:otherStyle>'
        '</p:txStyles>';
  }();

  static final String _slideMasterRelsXml =
      '$_xmlHeader'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Id="rId1" '
      'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" '
      'Target="../slideLayouts/slideLayout1.xml"/>'
      '<Relationship Id="rId2" '
      'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/theme" '
      'Target="../theme/theme1.xml"/>'
      '</Relationships>';

  static final String _slideLayoutXml =
      '$_xmlHeader'
      '<p:sldLayout xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
      'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" '
      'xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" '
      'type="blank" preserve="1">'
      '<p:cSld name="空白"><p:spTree>$_groupShapeXml</p:spTree></p:cSld>'
      '<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>'
      '</p:sldLayout>';

  static final String _slideLayoutRelsXml =
      '$_xmlHeader'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Id="rId1" '
      'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideMaster" '
      'Target="../slideMasters/slideMaster1.xml"/>'
      '</Relationships>';

  static final String _slideRelsXml =
      '$_xmlHeader'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Id="rId1" '
      'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slideLayout" '
      'Target="../slideLayouts/slideLayout1.xml"/>'
      '</Relationships>';

  static const String _groupShapeXml =
      '<p:nvGrpSpPr>'
      '<p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/>'
      '</p:nvGrpSpPr><p:grpSpPr><a:xfrm>'
      '<a:off x="0" y="0"/><a:ext cx="0" cy="0"/>'
      '<a:chOff x="0" y="0"/><a:chExt cx="0" cy="0"/>'
      '</a:xfrm></p:grpSpPr>';

  static final String _rootRelsXml =
      '$_xmlHeader'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Id="rId1" '
      'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" '
      'Target="ppt/presentation.xml"/>'
      '<Relationship Id="rId2" '
      'Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" '
      'Target="docProps/core.xml"/>'
      '<Relationship Id="rId3" '
      'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" '
      'Target="docProps/app.xml"/>'
      '</Relationships>';

  static String _coreXml(String title) {
    final now = DateTime.now().toUtc().toIso8601String();
    final safeTitle = xmlEscape(title.trim().isEmpty ? 'Astra Universal Converter' : title.trim());
    return '$_xmlHeader'
        '<cp:coreProperties '
        'xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" '
        'xmlns:dcterms="http://purl.org/dc/terms/" '
        'xmlns:dcmitype="http://purl.org/dc/dcmitype/" '
        'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">'
        '<dc:title>$safeTitle</dc:title>'
        '<dc:creator>Astra Universal Converter</dc:creator>'
        '<cp:lastModifiedBy>Astra Universal Converter</cp:lastModifiedBy>'
        '<dcterms:created xsi:type="dcterms:W3CDTF">$now</dcterms:created>'
        '<dcterms:modified xsi:type="dcterms:W3CDTF">$now</dcterms:modified>'
        '</cp:coreProperties>';
  }

  static String _appXml(int slideCount) =>
      '$_xmlHeader'
      '<Properties '
      'xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties" '
      'xmlns:vt="http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes">'
      '<Application>Astra Universal Converter</Application>'
      '<PresentationFormat>宽屏</PresentationFormat>'
      '<Slides>$slideCount</Slides>'
      '<Company></Company>'
      '<AppVersion>1.6</AppVersion>'
      '</Properties>';

  static String get _themeXml =>
      '$_xmlHeader'
      '<a:theme xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
      'name="Astra Universal Converter">'
      '<a:themeElements>'
      '<a:clrScheme name="Astra Universal Converter">'
      '<a:dk1><a:srgbClr val="1F2937"/></a:dk1>'
      '<a:lt1><a:srgbClr val="FFFFFF"/></a:lt1>'
      '<a:dk2><a:srgbClr val="374151"/></a:dk2>'
      '<a:lt2><a:srgbClr val="F3F4F6"/></a:lt2>'
      '<a:accent1><a:srgbClr val="2563EB"/></a:accent1>'
      '<a:accent2><a:srgbClr val="7C3AED"/></a:accent2>'
      '<a:accent3><a:srgbClr val="059669"/></a:accent3>'
      '<a:accent4><a:srgbClr val="D97706"/></a:accent4>'
      '<a:accent5><a:srgbClr val="DC2626"/></a:accent5>'
      '<a:accent6><a:srgbClr val="0891B2"/></a:accent6>'
      '<a:hlink><a:srgbClr val="2563EB"/></a:hlink>'
      '<a:folHlink><a:srgbClr val="7C3AED"/></a:folHlink>'
      '</a:clrScheme>'
      '<a:fontScheme name="Astra Universal Converter">'
      '<a:majorFont><a:latin typeface="Arial"/><a:ea typeface="Microsoft YaHei"/>'
      '<a:cs typeface="Arial"/></a:majorFont>'
      '<a:minorFont><a:latin typeface="Arial"/><a:ea typeface="Microsoft YaHei"/>'
      '<a:cs typeface="Arial"/></a:minorFont>'
      '</a:fontScheme>'
      '<a:fmtScheme name="Astra Universal Converter">'
      '<a:fillStyleLst>'
      '<a:solidFill><a:schemeClr val="phClr"/></a:solidFill>'
      '<a:solidFill><a:schemeClr val="phClr"><a:tint val="50000"/></a:schemeClr></a:solidFill>'
      '<a:solidFill><a:schemeClr val="phClr"><a:shade val="50000"/></a:schemeClr></a:solidFill>'
      '</a:fillStyleLst>'
      '<a:lnStyleLst>'
      '<a:ln w="6350" cap="flat" cmpd="sng" algn="ctr"><a:solidFill>'
      '<a:schemeClr val="phClr"/></a:solidFill><a:prstDash val="solid"/></a:ln>'
      '<a:ln w="12700" cap="flat" cmpd="sng" algn="ctr"><a:solidFill>'
      '<a:schemeClr val="phClr"/></a:solidFill><a:prstDash val="solid"/></a:ln>'
      '<a:ln w="19050" cap="flat" cmpd="sng" algn="ctr"><a:solidFill>'
      '<a:schemeClr val="phClr"/></a:solidFill><a:prstDash val="solid"/></a:ln>'
      '</a:lnStyleLst>'
      '<a:effectStyleLst>'
      '<a:effectStyle><a:effectLst/></a:effectStyle>'
      '<a:effectStyle><a:effectLst/></a:effectStyle>'
      '<a:effectStyle><a:effectLst/></a:effectStyle>'
      '</a:effectStyleLst>'
      '<a:bgFillStyleLst>'
      '<a:solidFill><a:schemeClr val="phClr"/></a:solidFill>'
      '<a:solidFill><a:schemeClr val="phClr"><a:tint val="95000"/></a:schemeClr></a:solidFill>'
      '<a:solidFill><a:schemeClr val="phClr"><a:shade val="95000"/></a:schemeClr></a:solidFill>'
      '</a:bgFillStyleLst>'
      '</a:fmtScheme>'
      '</a:themeElements>'
      '</a:theme>';

  static const String _xmlHeader =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';

  static String? _hexColor(int? argb) {
    if (argb == null) return null;
    final rgb = argb & 0xFFFFFF;
    return rgb.toRadixString(16).padLeft(6, '0').toUpperCase();
  }

  static int _runSize(InlineRun run, int fallback) {
    final px = run.fontSize;
    if (px == null || px <= 0) return fallback;
    return (px * 75).round().clamp(800, 4000);
  }

  static String _alignValue(DocTextAlign align) {
    return switch (align) {
      DocTextAlign.left => 'l',
      DocTextAlign.center => 'ctr',
      DocTextAlign.right => 'r',
      DocTextAlign.justify => 'just',
    };
  }
}

class _Slide {
  _Slide(this.title, {this.titleSlide = false});

  final String title;
  final bool titleSlide;
  final List<_SlideItem> items = [];
  int usedHeight = 0;
}

sealed class _SlideItem {
  int get height;
}

class _TextItem extends _SlideItem {
  _TextItem(
    this.runs, {
    this.fontSize = 1800,
    this.bullet = false,
    this.level = 0,
    this.code = false,
    this.quote = false,
    this.bold = false,
    this.italic = false,
    this.color,
    this.align,
    this.spaceAfter = 600,
  });

  final List<InlineRun> runs;
  final int fontSize;
  final bool bullet;
  final int level;
  final bool code;
  final bool quote;
  final bool bold;
  final bool italic;
  final String? color;
  final DocTextAlign? align;
  final int spaceAfter;

  @override
  int get height {
    final text = runsToPlainText(runs);
    final explicit = '\n'.allMatches(text).length + 1;
    final perLine = code ? 42 : 36;
    final wrapped = math.max(1, (text.length / perLine).ceil()).toInt();
    final lines = math.max(explicit, wrapped).toInt();
    final lineHeight = code ? 230000 : (fontSize >= 2000 ? 380000 : 300000);
    return lines * lineHeight + 90000;
  }
}

class _TableItem extends _SlideItem {
  _TableItem(this.rows, {required this.headerRow});

  final List<List<String>> rows;
  final bool headerRow;

  @override
  int get height => rows.length * 360000 + 120000;
}

class _Paginator {
  final List<_Slide> slides = [];
  _Slide? current;

  void addTitleSlide(String title) {
    slides.add(_Slide(title, titleSlide: true));
  }

  _Slide _ensure(String fallbackTitle) {
    final existing = current;
    if (existing != null) return existing;
    final slide = _Slide(fallbackTitle);
    slides.add(slide);
    current = slide;
    return slide;
  }

  void start(String title) {
    final slide = _Slide(title);
    slides.add(slide);
    current = slide;
  }

  String _continued(String title) {
    const suffix = '（续）';
    final base = title.endsWith(suffix)
        ? title.substring(0, title.length - suffix.length)
        : title;
    return '$base$suffix';
  }

  void addText(_TextItem item, {required String fallbackTitle}) {
    if (item.height > PptxWriter._bodyLimit) {
      final text = runsToPlainText(item.runs);
      const chunkSize = 450;
      for (var start = 0; start < text.length; start += chunkSize) {
        final end = math.min(start + chunkSize, text.length).toInt();
        final chunk = text.substring(start, end);
        final chunkItem = _TextItem(
          [InlineRun(chunk)],
          fontSize: item.fontSize,
          bullet: item.bullet,
          level: item.level,
          code: item.code,
          quote: item.quote,
          bold: item.bold,
          italic: item.italic,
          color: item.color,
          align: item.align,
          spaceAfter: item.spaceAfter,
        );
        _add(chunkItem, fallbackTitle);
      }
      return;
    }
    _add(item, fallbackTitle);
  }

  void addCode(String text, {required String fallbackTitle}) {
    final lines = text.replaceAll('\r\n', '\n').split('\n');
    const chunkSize = 12;
    for (var start = 0; start < lines.length; start += chunkSize) {
      final end = math.min(start + chunkSize, lines.length).toInt();
      final chunk = lines.sublist(start, end).join('\n');
      if (chunk.trim().isEmpty) continue;
      _add(
        _TextItem([InlineRun(chunk)], code: true, fontSize: 1400),
        fallbackTitle,
      );
    }
  }

  void addTable(
    List<List<String>> rows, {
    required bool headerRow,
    required String fallbackTitle,
  }) {
    if (rows.isEmpty) return;
    final header = headerRow && rows.length > 1 ? rows.first : null;
    final body = header == null ? rows : rows.sublist(1);
    if (body.isEmpty) return;

    const maxRows = 9;
    var index = 0;
    var first = true;
    while (index < body.length) {
      final end = math.min(index + maxRows, body.length).toInt();
      final chunk = body.sublist(index, end);
      final tableRows = header == null ? chunk : [header, ...chunk];
      if (!first) {
        start(_continued(current?.title ?? fallbackTitle));
      } else if (current != null && current!.items.isNotEmpty) {
        start(
          _continued(current!.title.isEmpty ? fallbackTitle : current!.title),
        );
      } else {
        _ensure(fallbackTitle);
      }
      _add(_TableItem(tableRows, headerRow: header != null), fallbackTitle);
      first = false;
      index = end;
    }
  }

  void _add(_SlideItem item, String fallbackTitle) {
    var slide = _ensure(fallbackTitle);
    if (slide.items.isNotEmpty &&
        slide.usedHeight + item.height > PptxWriter._bodyLimit) {
      start(_continued(slide.title.isEmpty ? fallbackTitle : slide.title));
      slide = current!;
    }
    slide.items.add(item);
    slide.usedHeight += item.height;
  }
}
