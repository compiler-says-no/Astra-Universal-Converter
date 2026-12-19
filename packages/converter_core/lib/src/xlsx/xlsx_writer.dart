import 'dart:typed_data';

import '../internal/xml_utils.dart';
import '../internal/zip_writer.dart';
import '../models.dart';

/// 生成 .xlsx（SpreadsheetML）。字符串使用 inlineStr 精确保留文本，
/// 纯数字写入数值单元格，便于在 Excel 中直接计算。
class XlsxWriter {
  static Uint8List write(WorkbookModel workbook) {
    final sheets = workbook.sheets.isEmpty
        ? [SheetModel('Sheet1', [])]
        : workbook.sheets;
    final names = _uniqueSheetNames(sheets);

    final files = <String, String>{};
    files['[Content_Types].xml'] = _contentTypes(names.length);
    files['_rels/.rels'] = _rootRelsXml;
    files['xl/workbook.xml'] = _workbookXml(names);
    files['xl/_rels/workbook.xml.rels'] = _workbookRels(names.length);
    files['xl/styles.xml'] = _stylesXml;
    files['docProps/core.xml'] = _coreXml();
    files['docProps/app.xml'] = _appXml;

    for (var i = 0; i < sheets.length; i++) {
      files['xl/worksheets/sheet${i + 1}.xml'] = _sheetXml(sheets[i]);
    }
    return buildZip(files);
  }

  static List<String> _uniqueSheetNames(List<SheetModel> sheets) {
    final used = <String>{};
    final result = <String>[];
    for (var i = 0; i < sheets.length; i++) {
      var name = sheets[i].name.replaceAll(RegExp(r'[\[\]:*?/\\]'), '_').trim();
      if (name.isEmpty) name = 'Sheet${i + 1}';
      if (name.length > 31) name = name.substring(0, 31);
      var candidate = name;
      var suffix = 2;
      while (used.contains(candidate.toLowerCase())) {
        final tail = '_$suffix';
        candidate = '${name.substring(0, (name.length - tail.length).clamp(1, name.length))}$tail';
        suffix++;
      }
      used.add(candidate.toLowerCase());
      result.add(candidate);
    }
    return result;
  }

  static String _sheetXml(SheetModel sheet) {
    final columns = sheet.maxColumns == 0 ? 1 : sheet.maxColumns;
    final widths = List<double>.filled(columns, 8);
    for (final row in sheet.rows) {
      for (var c = 0; c < row.length && c < columns; c++) {
        final width = _displayWidth(row[c]) + 2.0;
        if (width > widths[c]) widths[c] = width;
      }
    }

    final buffer = StringBuffer()
      ..write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
      ..write('<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">')
      ..write('<dimension ref="A1:${_columnName(columns - 1)}${_max(1, sheet.rows.length)}"/>')
      ..write('<sheetViews><sheetView workbookViewId="0"/></sheetViews>')
      ..write('<sheetFormatPr defaultRowHeight="15"/>');

    if (sheet.rows.isNotEmpty) {
      buffer.write('<cols>');
      for (var c = 0; c < columns; c++) {
        final width = widths[c].clamp(8.0, 60.0);
        buffer.write('<col min="${c + 1}" max="${c + 1}" width="${width.toStringAsFixed(1)}" customWidth="1"/>');
      }
      buffer.write('</cols>');
    }

    buffer.write('<sheetData>');
    for (var r = 0; r < sheet.rows.length; r++) {
      final row = sheet.rows[r];
      buffer.write('<row r="${r + 1}">');
      for (var c = 0; c < row.length; c++) {
        final value = row[c];
        if (value.isEmpty) continue;
        final ref = '${_columnName(c)}${r + 1}';
        if (_isNumeric(value)) {
          buffer.write('<c r="$ref"><v>$value</v></c>');
        } else {
          buffer.write('<c r="$ref" t="inlineStr"><is><t xml:space="preserve">'
              '${xmlEscape(value)}</t></is></c>');
        }
      }
      buffer.write('</row>');
    }
    buffer.write('</sheetData></worksheet>');
    return buffer.toString();
  }

  static int _max(int a, int b) => a > b ? a : b;

  static bool _isNumeric(String value) {
    if (value.isEmpty || value.length > 15) return false;
    if (value.startsWith('0') && value.length > 1 && !value.startsWith('0.')) {
      return false; // 保留编号的前导零。
    }
    return RegExp(r'^-?(0|[1-9]\d*)(\.\d+)?$').hasMatch(value);
  }

  static double _displayWidth(String value) {
    var width = 0;
    for (final rune in value.runes) {
      width += rune > 0x2E80 ? 2 : 1;
    }
    return width.toDouble();
  }

  static String _columnName(int index) {
    var value = index + 1;
    final buffer = StringBuffer();
    while (value > 0) {
      final mod = (value - 1) % 26;
      buffer.write(String.fromCharCode(65 + mod));
      value = (value - 1) ~/ 26;
    }
    return buffer.toString().split('').reversed.join();
  }

  static String _workbookXml(List<String> names) {
    final buffer = StringBuffer()
      ..write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
      ..write('<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
          'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">')
      ..write('<bookViews><workbookView/></bookViews><sheets>');
    for (var i = 0; i < names.length; i++) {
      buffer.write('<sheet name="${xmlEscape(names[i])}" sheetId="${i + 1}" r:id="rId${i + 1}"/>');
    }
    buffer.write('</sheets></workbook>');
    return buffer.toString();
  }

  static String _workbookRels(int sheetCount) {
    final buffer = StringBuffer()
      ..write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
      ..write('<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">');
    for (var i = 1; i <= sheetCount; i++) {
      buffer.write('<Relationship Id="rId$i" '
          'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" '
          'Target="worksheets/sheet$i.xml"/>');
    }
    buffer.write('<Relationship Id="rId${sheetCount + 1}" '
        'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" '
        'Target="styles.xml"/>');
    buffer.write('</Relationships>');
    return buffer.toString();
  }

  static String _contentTypes(int sheetCount) {
    final buffer = StringBuffer()
      ..write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
      ..write('<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
          '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
          '<Default Extension="xml" ContentType="application/xml"/>'
          '<Override PartName="/xl/workbook.xml" '
          'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
          '<Override PartName="/xl/styles.xml" '
          'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>');
    for (var i = 1; i <= sheetCount; i++) {
      buffer.write('<Override PartName="/xl/worksheets/sheet$i.xml" '
          'ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>');
    }
    buffer.write('<Override PartName="/docProps/core.xml" '
        'ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>'
        '<Override PartName="/docProps/app.xml" '
        'ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/>'
        '</Types>');
    return buffer.toString();
  }

  static String _coreXml() {
    final now = DateTime.now().toUtc().toIso8601String().split('.').first;
    return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<cp:coreProperties '
        'xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" '
        'xmlns:dcterms="http://purl.org/dc/terms/" '
        'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">'
        '<dc:creator>Astra Universal Converter</dc:creator>'
        '<dcterms:created xsi:type="dcterms:W3CDTF">${now}Z</dcterms:created>'
        '<dcterms:modified xsi:type="dcterms:W3CDTF">${now}Z</dcterms:modified>'
        '</cp:coreProperties>';
  }

  static const String _rootRelsXml =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Id="rId1" '
      'Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" '
      'Target="xl/workbook.xml"/>'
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

  static const String _stylesXml =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
      '<fonts count="1"><font><sz val="11"/><color theme="1"/><name val="Calibri"/>'
      '<family val="2"/></font></fonts>'
      '<fills count="2"><fill><patternFill patternType="none"/></fill>'
      '<fill><patternFill patternType="gray125"/></fill></fills>'
      '<borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>'
      '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
      '<cellXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/></cellXfs>'
      '<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>'
      '</styleSheet>';
}
