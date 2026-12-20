import 'dart:convert';
import 'dart:typed_data';

import 'package:xml/xml.dart';
import 'package:yaml/yaml.dart';

import '../formats.dart';
import '../internal/text_codec.dart';
import '../models.dart';
import 'toml_codec.dart';

/// JSON / YAML / TOML / XML 的结构化数据读写与表格互转。
class DataCodec {
  static dynamic parse(Uint8List input, FileFormat format) {
    final text = decodeTextBytes(input).text;
    try {
      switch (format) {
        case FileFormat.json:
          return jsonDecode(text);
        case FileFormat.yaml:
          return _normalize(loadYaml(text));
        case FileFormat.toml:
          return TomlCodec.parse(text);
        case FileFormat.xml:
          return _fromXml(text);
        default:
          throw FormatException('${format.label} 不是结构化数据格式。');
      }
    } on FormatException {
      rethrow;
    } catch (error) {
      throw FormatException('${format.label} 解析失败：$error');
    }
  }

  static String serialize(dynamic data, FileFormat format) {
    switch (format) {
      case FileFormat.json:
        return const JsonEncoder.withIndent('  ').convert(data);
      case FileFormat.yaml:
        final buffer = StringBuffer();
        _writeYaml(buffer, data, 0);
        return buffer.toString().trimRight();
      case FileFormat.toml:
        return TomlCodec.serialize(data);
      case FileFormat.xml:
        return _toXml(data);
      default:
        throw FormatException('${format.label} 不是结构化数据格式。');
    }
  }

  /// 把任意结构化数据整理为二维表格（字符串单元格）。
  static List<List<String>> toRows(dynamic data) {
    if (data is List) {
      if (data.isEmpty) return const [
        ['value']
      ];
      if (data.every((item) => item is Map)) {
        final headers = <String>[];
        for (final item in data) {
          for (final key in (item as Map).keys) {
            final name = key.toString();
            if (!headers.contains(name)) headers.add(name);
          }
        }
        if (headers.isEmpty) return const [
          ['value']
        ];
        return [
          headers,
          for (final item in data)
            [for (final header in headers) _cell((item as Map)[header])],
        ];
      }
      return [
        ['value'],
        for (final item in data) [_cell(item)],
      ];
    }
    if (data is Map) {
      for (final value in data.values) {
        if (value is List &&
            value.isNotEmpty &&
            value.every((item) => item is Map)) {
          return toRows(value);
        }
      }
      if (data.isEmpty) return const [
        ['key', 'value']
      ];
      return [
        ['key', 'value'],
        for (final entry in data.entries)
          [entry.key.toString(), _cell(entry.value)],
      ];
    }
    return [
      ['value'],
      [_cell(data)],
    ];
  }

  /// 二维表格 → 对象数组（首行作为列名）。
  static dynamic fromRows(List<List<String>> rows) {
    if (rows.length < 2) {
      if (rows.isEmpty) return <dynamic>[];
      final headers = _headers(rows.first);
      return [
        {for (final header in headers) header: ''}
      ];
    }
    final headers = _headers(rows.first);
    return [
      for (final row in rows.skip(1))
        {
          for (var i = 0; i < headers.length; i++)
            headers[i]: i < row.length ? row[i] : '',
        }
    ];
  }

  static List<String> _headers(List<String> row) {
    return [
      for (var i = 0; i < row.length; i++)
        row[i].trim().isEmpty ? '列${i + 1}' : row[i].trim(),
    ];
  }

  static dynamic fromWorkbook(WorkbookModel workbook) {
    if (workbook.sheets.length == 1) {
      return fromRows(workbook.sheets.first.rows);
    }
    return {
      for (final sheet in workbook.sheets) sheet.name: fromRows(sheet.rows),
    };
  }

  static dynamic fromDoc(DocModel document) {
    return {
      'title': document.title,
      'text': document.toPlainText(),
    };
  }

  static WorkbookModel toWorkbook(dynamic data) {
    return WorkbookModel([SheetModel('Sheet1', toRows(data))]);
  }

  static DocModel toDoc(dynamic data, String title) {
    final rows = toRows(data);
    return DocModel(title: title, blocks: [TableBlock(rows)]);
  }

  static String _cell(dynamic value) {
    if (value == null) return '';
    if (value is String) return value;
    if (value is num || value is bool) return value.toString();
    return jsonEncode(value);
  }

  static dynamic _normalize(dynamic value) {
    if (value is YamlMap) {
      return {
        for (final entry in value.entries)
          entry.key.toString(): _normalize(entry.value),
      };
    }
    if (value is YamlList) {
      return [for (final item in value) _normalize(item)];
    }
    return value;
  }

  // ---------------------------------------------------------------------------
  // XML
  // ---------------------------------------------------------------------------

  static Map<String, dynamic> _fromXml(String text) {
    final document = XmlDocument.parse(text);
    final root = document.rootElement;
    return {root.name.local: _xmlNode(root)};
  }

  static dynamic _xmlNode(XmlElement element) {
    final elements = element.childElements.toList();
    final attributes = element.attributes;
    final text = element.innerText.trim();
    if (elements.isEmpty && attributes.isEmpty) {
      return text;
    }
    final map = <String, dynamic>{
      for (final attribute in attributes)
        '@${attribute.name.local}': attribute.value,
    };
    if (elements.isEmpty) {
      if (text.isNotEmpty) map['#text'] = text;
      return map;
    }
    final grouped = <String, List<XmlElement>>{};
    for (final child in elements) {
      grouped.putIfAbsent(child.name.local, () => []).add(child);
    }
    for (final entry in grouped.entries) {
      final nodes = entry.value.map(_xmlNode).toList();
      map[entry.key] = nodes.length == 1 ? nodes.first : nodes;
    }
    if (text.isNotEmpty) map['#text'] = text;
    return map;
  }

  static String _toXml(dynamic data) {
    late final XmlElement root;
    if (data is Map && data.length == 1) {
      final entry = data.entries.first;
      root = _xmlElement(entry.key.toString(), entry.value);
    } else {
      root = _xmlElement('root', data);
    }
    return XmlDocument([root]).toXmlString(pretty: true, indent: '  ');
  }

  static XmlElement _xmlElement(String name, dynamic value) {
    final safe = _xmlName(name);
    if (value is Map) {
      final attributes = <XmlAttribute>[];
      final children = <XmlNode>[];
      for (final entry in value.entries) {
        final key = entry.key.toString();
        if (key.startsWith('@')) {
          attributes.add(
            XmlAttribute(XmlName(_xmlName(key.substring(1))), _cell(entry.value)),
          );
        } else if (key == '#text') {
          children.add(XmlText(_cell(entry.value)));
        } else if (entry.value is List) {
          for (final item in entry.value as List) {
            children.add(_xmlElement(key, item));
          }
        } else {
          children.add(_xmlElement(key, entry.value));
        }
      }
      return XmlElement(XmlName(safe), attributes, children);
    }
    if (value is List) {
      return XmlElement(
        XmlName(safe),
        const [],
        [
          for (final item in value) _xmlElement('item', item),
        ],
      );
    }
    return XmlElement(XmlName(safe), const [], [
      XmlText(_cell(value)),
    ]);
  }

  static String _xmlName(String name) {
    var value = name.replaceAll(RegExp(r'[^A-Za-z0-9_.\-]'), '_');
    if (value.isEmpty) value = 'item';
    if (RegExp(r'^[0-9.\-]').hasMatch(value)) value = '_$value';
    return value;
  }

  // ---------------------------------------------------------------------------
  // YAML
  // ---------------------------------------------------------------------------

  static void _writeYaml(StringBuffer out, dynamic value, int indent) {
    final pad = '  ' * indent;
    if (value is Map) {
      if (value.isEmpty) {
        out.writeln('${pad}{}');
        return;
      }
      for (final entry in value.entries) {
        final key = _yamlKey(entry.key.toString());
        final item = entry.value;
        if (_isBlock(item)) {
          out.writeln('$pad$key:');
          _writeYaml(out, item, indent + 1);
        } else {
          out.writeln('$pad$key: ${_yamlInline(item)}');
        }
      }
      return;
    }
    if (value is List) {
      if (value.isEmpty) {
        out.writeln('${pad}[]');
        return;
      }
      for (final item in value) {
        if (item is Map && item.isNotEmpty) {
          final entries = item.entries.toList();
          final first = entries.first;
          final firstKey = _yamlKey(first.key.toString());
          if (_isBlock(first.value)) {
            out.writeln('$pad- $firstKey:');
            _writeYaml(out, first.value, indent + 2);
          } else {
            out.writeln('$pad- $firstKey: ${_yamlInline(first.value)}');
          }
          for (final entry in entries.skip(1)) {
            final key = _yamlKey(entry.key.toString());
            if (_isBlock(entry.value)) {
              out.writeln('$pad  $key:');
              _writeYaml(out, entry.value, indent + 2);
            } else {
              out.writeln('$pad  $key: ${_yamlInline(entry.value)}');
            }
          }
        } else if (_isBlock(item)) {
          out.writeln('$pad-');
          _writeYaml(out, item, indent + 1);
        } else {
          out.writeln('$pad- ${_yamlInline(item)}');
        }
      }
      return;
    }
    out.writeln('$pad${_yamlInline(value)}');
  }

  static bool _isBlock(dynamic value) =>
      (value is Map && value.isNotEmpty) || (value is List && value.isNotEmpty);

  static String _yamlKey(String key) {
    if (RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_\-]*$').hasMatch(key)) return key;
    return jsonEncode(key);
  }

  static String _yamlInline(dynamic value) {
    if (value == null) return 'null';
    if (value is bool || value is num) return '$value';
    if (value is Map && value.isEmpty) return '{}';
    if (value is List && value.isEmpty) return '[]';
    if (value is String) {
      if (value.isEmpty) return "''";
      final plain = RegExp(r'^[A-Za-z0-9_./\-]+$').hasMatch(value) &&
          !const {'true', 'false', 'null', 'yes', 'no', 'on', 'off'}
              .contains(value.toLowerCase()) &&
          num.tryParse(value) == null;
      return plain ? value : jsonEncode(value);
    }
    return jsonEncode(value);
  }
}
