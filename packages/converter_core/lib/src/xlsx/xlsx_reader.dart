import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../internal/xml_utils.dart';
import '../models.dart';

/// 读取 .xlsx：工作表顺序、共享字符串、单元格类型与常见日期格式。
/// v1 不计算公式（使用 Excel 保存的缓存值），不还原合并单元格与图表。
class XlsxReader {
  static WorkbookModel read(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final workbookEntry = _findEntry(archive, 'xl/workbook.xml');
    if (workbookEntry == null) {
      throw const FormatException('不是有效的 Excel 文档：缺少 xl/workbook.xml');
    }

    final workbookDoc = XmlDocument.parse(
      utf8.decode(workbookEntry.content as List<int>, allowMalformed: true),
    );
    final rels = _readRelationships(archive);
    final sharedStrings = _readSharedStrings(archive);
    final styles = _readStyles(archive);
    final date1904 = _workbookUses1904(workbookDoc);

    final sheets = <SheetModel>[];
    for (final sheet in descendants(workbookDoc.rootElement, 'sheet')) {
      final name = attr(sheet, 'name') ?? 'Sheet${sheets.length + 1}';
      final relId = _relationshipId(sheet);
      var target = relId == null ? null : rels[relId];
      target ??= 'worksheets/sheet${sheets.length + 1}.xml';
      final path = _resolvePath(target);
      final entry = _findEntry(archive, path);
      if (entry == null) continue;

      final XmlDocument sheetDoc;
      try {
        sheetDoc = XmlDocument.parse(
          utf8.decode(entry.content as List<int>, allowMalformed: true),
        );
      } catch (_) {
        continue;
      }

      final rows = _readRows(
        sheetDoc.rootElement,
        sharedStrings,
        styles,
        date1904: date1904,
      );
      sheets.add(SheetModel(name, rows));
    }

    if (sheets.isEmpty) {
      throw const FormatException('Excel 文档中没有可读取的工作表');
    }
    return WorkbookModel(sheets);
  }

  static ArchiveFile? _findEntry(Archive archive, String name) {
    final lower = name.toLowerCase();
    for (final file in archive.files) {
      if (file.name.toLowerCase() == lower) return file;
    }
    return null;
  }

  static Map<String, String> _readRelationships(Archive archive) {
    final result = <String, String>{};
    final entry = _findEntry(archive, 'xl/_rels/workbook.xml.rels');
    if (entry == null) return result;
    try {
      final doc = XmlDocument.parse(
        utf8.decode(entry.content as List<int>, allowMalformed: true),
      );
      for (final rel in descendants(doc.rootElement, 'Relationship')) {
        final id = attr(rel, 'Id');
        final target = attr(rel, 'Target');
        if (id != null && target != null) result[id] = target;
      }
    } catch (_) {
      // 关系文件损坏时按默认命名回退。
    }
    return result;
  }

  static String? _relationshipId(XmlElement element) {
    for (final attribute in element.attributes) {
      if (attribute.name.local == 'id' && attribute.name.prefix == 'r') {
        return attribute.value;
      }
    }
    return null;
  }

  static String _resolvePath(String target) {
    var value = target.replaceAll('\\', '/');
    if (value.startsWith('/')) return value.substring(1);
    if (value.startsWith('xl/')) return p.posix.normalize(value);
    return p.posix.normalize('xl/$value');
  }

  static bool _workbookUses1904(XmlDocument workbookDoc) {
    final pr = firstDescendant(workbookDoc.rootElement, 'workbookPr');
    if (pr == null) return false;
    final value = attr(pr, 'date1904')?.toLowerCase();
    return value == '1' || value == 'true';
  }

  static List<String> _readSharedStrings(Archive archive) {
    final entry = _findEntry(archive, 'xl/sharedStrings.xml');
    if (entry == null) return const [];
    try {
      final doc = XmlDocument.parse(
        utf8.decode(entry.content as List<int>, allowMalformed: true),
      );
      return descendants(doc.rootElement, 'si').map(_sharedStringText).toList();
    } catch (_) {
      return const [];
    }
  }

  static String _sharedStringText(XmlElement si) {
    final buffer = StringBuffer();
    for (final child in si.childElements) {
      if (child.name.local == 't') {
        buffer.write(child.innerText);
      } else if (child.name.local == 'r') {
        final t = firstChildElement(child, 't');
        if (t != null) buffer.write(t.innerText);
      }
    }
    return buffer.toString();
  }

  static _Styles _readStyles(Archive archive) {
    final entry = _findEntry(archive, 'xl/styles.xml');
    if (entry == null) return const _Styles([_CellFormat.none()]);
    try {
      final doc = XmlDocument.parse(
        utf8.decode(entry.content as List<int>, allowMalformed: true),
      );
      final customFormats = <int, String>{};
      for (final numFmt in descendants(doc.rootElement, 'numFmt')) {
        final id = int.tryParse(attr(numFmt, 'numFmtId') ?? '');
        final code = attr(numFmt, 'formatCode');
        if (id != null && code != null) customFormats[id] = code;
      }

      final formats = <_CellFormat>[];
      final cellXfs = firstDescendant(doc.rootElement, 'cellXfs');
      if (cellXfs != null) {
        for (final xf in childElements(cellXfs, 'xf')) {
          final numFmtId = int.tryParse(attr(xf, 'numFmtId') ?? '') ?? 0;
          formats.add(_classifyFormat(numFmtId, customFormats[numFmtId]));
        }
      }
      return _Styles(formats.isEmpty ? const [_CellFormat.none()] : formats);
    } catch (_) {
      return const _Styles([_CellFormat.none()]);
    }
  }

  static _CellFormat _classifyFormat(int id, String? customCode) {
    if (customCode != null) {
      return _classifyFormatCode(customCode);
    }
    // Excel 内置日期/时间格式编号。
    if ((id >= 14 && id <= 22) ||
        (id >= 27 && id <= 36) ||
        (id >= 45 && id <= 47) ||
        (id >= 50 && id <= 58)) {
      return const _CellFormat(_CellFormatKind.datetime);
    }
    return const _CellFormat.none();
  }

  static _CellFormat _classifyFormatCode(String code) {
    // 去掉引号内文本与方括号条件，避免把 "年" 等字面量当成日期标记。
    var cleaned = code.replaceAll(RegExp(r'"[^"]*"'), '');
    cleaned = cleaned.replaceAll(RegExp(r'\[[^\]]*\]'), '');
    final hasDate = RegExp(r'[yd]', caseSensitive: false).hasMatch(cleaned);
    final hasMonthOrMinute = RegExp(r'm', caseSensitive: false).hasMatch(cleaned);
    final hasTime = RegExp(r'[hs]', caseSensitive: false).hasMatch(cleaned);
    if (!hasDate && !hasMonthOrMinute && !hasTime) {
      return const _CellFormat.none();
    }
    if (hasDate && hasTime) {
      return const _CellFormat(_CellFormatKind.datetime);
    }
    if (hasTime && !hasDate) {
      return const _CellFormat(_CellFormatKind.time);
    }
    return const _CellFormat(_CellFormatKind.date);
  }

  static List<List<String>> _readRows(
    XmlElement root,
    List<String> sharedStrings,
    _Styles styles, {
    required bool date1904,
  }) {
    final rows = <List<String>>[];
    final sheetData = firstDescendant(root, 'sheetData');
    if (sheetData == null) return rows;

    for (final rowElement in childElements(sheetData, 'row')) {
      final rowIndex = int.tryParse(attr(rowElement, 'r') ?? '');
      if (rowIndex != null) {
        while (rows.length < rowIndex - 1) {
          rows.add(<String>[]);
        }
      }

      final cells = <int, String>{};
      var maxIndex = -1;
      for (final cell in childElements(rowElement, 'c')) {
        final ref = attr(cell, 'r');
        final column = ref == null ? maxIndex + 1 : _columnIndex(ref);
        final value = _cellValue(cell, sharedStrings, styles, date1904: date1904);
        if (column > maxIndex) maxIndex = column;
        if (value.isNotEmpty) cells[column] = value;
      }

      if (maxIndex < 0) {
        rows.add(<String>[]);
        continue;
      }
      final row = List<String>.filled(maxIndex + 1, '');
      cells.forEach((index, value) {
        row[index] = value;
      });
      rows.add(row);
    }

    // 去掉表格末尾的空行。
    while (rows.isNotEmpty && rows.last.every((cell) => cell.isEmpty)) {
      rows.removeLast();
    }
    return rows;
  }

  static String _cellValue(
    XmlElement cell,
    List<String> sharedStrings,
    _Styles styles, {
    required bool date1904,
  }) {
    final type = attr(cell, 't');
    final styleIndex = int.tryParse(attr(cell, 's') ?? '') ?? 0;

    if (type == 'inlineStr') {
      final inlineString = firstChildElement(cell, 'is');
      if (inlineString == null) return '';
      return _sharedStringText(inlineString);
    }

    final v = firstChildElement(cell, 'v')?.innerText ?? '';
    if (v.isEmpty) return '';

    switch (type) {
      case 's':
        final index = int.tryParse(v);
        if (index == null || index < 0 || index >= sharedStrings.length) {
          return '';
        }
        return sharedStrings[index];
      case 'b':
        return v == '1' ? 'TRUE' : 'FALSE';
      case 'str':
      case 'e':
        return v;
      default:
        final number = double.tryParse(v);
        if (number == null) return v;
        final format = styles.formatAt(styleIndex);
        if (format.kind != _CellFormatKind.none) {
          return _formatExcelDate(number, format.kind, date1904: date1904);
        }
        return _formatNumber(number, v);
    }
  }

  static String _formatNumber(double number, String raw) {
    if (number == number.roundToDouble() && number.abs() < 1e15) {
      return number.toInt().toString();
    }
    // 保留原始精度，避免浮点尾差。
    return raw;
  }

  static String _formatExcelDate(
    double serial,
    _CellFormatKind kind, {
    required bool date1904,
  }) {
    if (serial < 0 || serial > 2958465) return serial.toString();
    final base = date1904 ? DateTime.utc(1904, 1, 1) : DateTime.utc(1899, 12, 30);
    final milliseconds = (serial * 86400000).round();
    final date = base.add(Duration(milliseconds: milliseconds));

    String two(int v) => v.toString().padLeft(2, '0');
    final datePart = '${date.year}-${two(date.month)}-${two(date.day)}';
    final hasTime = date.hour != 0 || date.minute != 0 || date.second != 0;
    final timePart =
        '${two(date.hour)}:${two(date.minute)}${date.second != 0 ? ':${two(date.second)}' : ''}';

    switch (kind) {
      case _CellFormatKind.date:
        return datePart;
      case _CellFormatKind.time:
        return timePart;
      case _CellFormatKind.datetime:
        return hasTime ? '$datePart $timePart' : datePart;
      case _CellFormatKind.none:
        return serial.toString();
    }
  }

  static int _columnIndex(String reference) {
    var value = 0;
    for (final unit in reference.codeUnits) {
      if (unit >= 65 && unit <= 90) {
        value = value * 26 + (unit - 64);
      } else if (unit >= 97 && unit <= 122) {
        value = value * 26 + (unit - 96);
      } else {
        break;
      }
    }
    return value - 1;
  }
}

enum _CellFormatKind { none, date, time, datetime }

class _CellFormat {
  const _CellFormat(this.kind);
  const _CellFormat.none() : kind = _CellFormatKind.none;
  final _CellFormatKind kind;
}

class _Styles {
  const _Styles(this.formats);
  final List<_CellFormat> formats;

  _CellFormat formatAt(int index) {
    if (index < 0 || index >= formats.length) return const _CellFormat.none();
    return formats[index];
  }
}
