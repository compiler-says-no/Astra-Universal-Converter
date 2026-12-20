import 'dart:convert';

/// 轻量 TOML 读写器（纯 Dart，无外部依赖）。
///
/// 支持：键值、字符串（基本/字面量）、数字、布尔、数组、内联表、`[table]`
/// 与 `[[array.of.tables]]`。日期时间按字符串保留；不支持多行字符串。
class TomlCodec {
  static Map<String, dynamic> parse(String source) {
    final root = <String, dynamic>{};
    var current = root;
    final lines = source.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
    for (var index = 0; index < lines.length; index++) {
      var line = lines[index].trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      if (line.startsWith('[[') && line.endsWith(']]')) {
        final path = _parsePath(line.substring(2, line.length - 2).trim());
        if (path.isEmpty) throw FormatException('TOML 第 ${index + 1} 行：表名不能为空。');
        final parent = _ensureTable(root, path.sublist(0, path.length - 1));
        final key = path.last;
        final list = parent.putIfAbsent(key, () => <dynamic>[]) as List<dynamic>;
        final table = <String, dynamic>{};
        list.add(table);
        current = table;
        continue;
      }
      if (line.startsWith('[') && line.endsWith(']')) {
        final path = _parsePath(line.substring(1, line.length - 1).trim());
        if (path.isEmpty) throw FormatException('TOML 第 ${index + 1} 行：表名不能为空。');
        current = _ensureTable(root, path);
        continue;
      }
      final eq = _findEquals(line);
      if (eq < 0) {
        throw FormatException('TOML 第 ${index + 1} 行格式不正确：$line');
      }
      final keyPart = line.substring(0, eq).trim();
      var valuePart = line.substring(eq + 1).trim();
      // 支持值跨行（数组 / 内联表未闭合时继续拼接）。
      while (!_isComplete(valuePart) && index + 1 < lines.length) {
        index++;
        valuePart = '$valuePart\n${lines[index].trim()}';
      }
      final path = _parsePath(keyPart);
      if (path.isEmpty) throw FormatException('TOML 第 ${index + 1} 行：键不能为空。');
      final target = _ensureTable(current, path.sublist(0, path.length - 1));
      target[path.last] = _parseValue(valuePart.trim(), index + 1);
    }
    return root;
  }

  static String serialize(dynamic value) {
    if (value is! Map) {
      // 顶层不是表时包一层，保证 TOML 合法。
      return 'value = ${_writeValue(value)}\n';
    }
    final buffer = StringBuffer();
    _writeTable(buffer, value.cast<String, dynamic>(), const []);
    return buffer.toString();
  }

  static void _writeTable(
    StringBuffer out,
    Map<String, dynamic> table,
    List<String> path,
  ) {
    for (final entry in table.entries) {
      final value = entry.value;
      if (value is Map) continue;
      if (value is List && value.isNotEmpty && value.every((e) => e is Map)) {
        continue;
      }
      out.writeln('${_key(entry.key)} = ${_writeValue(value)}');
    }
    for (final entry in table.entries) {
      final value = entry.value;
      if (value is Map) {
        final childPath = [...path, entry.key];
        out.writeln();
        out.writeln('[${childPath.map(_key).join('.')}]');
        _writeTable(out, value.cast<String, dynamic>(), childPath);
      } else if (value is List &&
          value.isNotEmpty &&
          value.every((e) => e is Map)) {
        for (final item in value) {
          final childPath = [...path, entry.key];
          out.writeln();
          out.writeln('[[${childPath.map(_key).join('.')}]]');
          _writeTable(out, (item as Map).cast<String, dynamic>(), childPath);
        }
      }
    }
  }

  static String _key(String key) {
    if (RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(key)) return key;
    return jsonEncode(key);
  }

  static String _writeValue(dynamic value) {
    if (value == null) return '""';
    if (value is bool || value is num) return '$value';
    if (value is String) return jsonEncode(value);
    if (value is List) {
      return '[${value.map(_writeValue).join(', ')}]';
    }
    if (value is Map) {
      final entries = value.entries
          .map((e) => '${_key(e.key.toString())} = ${_writeValue(e.value)}')
          .join(', ');
      return '{$entries}';
    }
    return jsonEncode(value.toString());
  }

  static bool _isComplete(String value) {
    var depth = 0;
    var inString = false;
    var quote = '';
    for (var i = 0; i < value.length; i++) {
      final ch = value[i];
      if (inString) {
        if (ch == '\\' && quote == '"') {
          i++;
          continue;
        }
        if (ch == quote) inString = false;
        continue;
      }
      if (ch == '"' || ch == "'") {
        inString = true;
        quote = ch;
        continue;
      }
      if (ch == '[' || ch == '{') depth++;
      if (ch == ']' || ch == '}') depth--;
    }
    return depth <= 0 && !inString;
  }

  static int _findEquals(String line) {
    var inString = false;
    var quote = '';
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (inString) {
        if (ch == '\\' && quote == '"') {
          i++;
          continue;
        }
        if (ch == quote) inString = false;
        continue;
      }
      if (ch == '"' || ch == "'") {
        inString = true;
        quote = ch;
        continue;
      }
      if (ch == '#') return -1;
      if (ch == '=') return i;
    }
    return -1;
  }

  static List<String> _parsePath(String text) {
    final parts = <String>[];
    var buffer = StringBuffer();
    var inString = false;
    var quote = '';
    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (inString) {
        if (ch == '\\' && quote == '"' && i + 1 < text.length) {
          buffer.write(text[++i]);
          continue;
        }
        if (ch == quote) {
          inString = false;
        } else {
          buffer.write(ch);
        }
        continue;
      }
      if (ch == '"' || ch == "'") {
        inString = true;
        quote = ch;
      } else if (ch == '.') {
        parts.add(buffer.toString().trim());
        buffer = StringBuffer();
      } else {
        buffer.write(ch);
      }
    }
    if (buffer.isNotEmpty) parts.add(buffer.toString().trim());
    return parts.where((p) => p.isNotEmpty).toList();
  }

  static Map<String, dynamic> _ensureTable(
    Map<String, dynamic> root,
    List<String> path,
  ) {
    var current = root;
    for (final key in path) {
      final existing = current[key];
      if (existing is Map<String, dynamic>) {
        current = existing;
      } else if (existing is List && existing.isNotEmpty && existing.last is Map) {
        current = (existing.last as Map).cast<String, dynamic>();
      } else {
        final created = <String, dynamic>{};
        current[key] = created;
        current = created;
      }
    }
    return current;
  }

  static dynamic _parseValue(String text, int line) {
    var value = text.trim();
    if (value.isEmpty) return '';
    // 去掉行尾注释（不在引号内的 #）。
    value = _stripComment(value).trim();
    if (value.startsWith('"') && value.endsWith('"') && value.length >= 2) {
      try {
        return jsonDecode(value);
      } catch (_) {
        return value.substring(1, value.length - 1);
      }
    }
    if (value.startsWith("'") && value.endsWith("'") && value.length >= 2) {
      return value.substring(1, value.length - 1);
    }
    if (value == 'true') return true;
    if (value == 'false') return false;
    if (value.startsWith('[') && value.endsWith(']')) {
      final inner = value.substring(1, value.length - 1);
      return [
        for (final part in _splitTopLevel(inner))
          if (part.trim().isNotEmpty) _parseValue(part, line),
      ];
    }
    if (value.startsWith('{') && value.endsWith('}')) {
      final inner = value.substring(1, value.length - 1);
      final map = <String, dynamic>{};
      for (final part in _splitTopLevel(inner)) {
        if (part.trim().isEmpty) continue;
        final eq = _findEquals(part);
        if (eq < 0) {
          throw FormatException('TOML 第 $line 行：内联表格式不正确。');
        }
        final keys = _parsePath(part.substring(0, eq).trim());
        if (keys.isEmpty) {
          throw FormatException('TOML 第 $line 行：内联表键为空。');
        }
        final target = _ensureTable(map, keys.sublist(0, keys.length - 1));
        target[keys.last] = _parseValue(part.substring(eq + 1), line);
      }
      return map;
    }
    final normalized = value.replaceAll('_', '');
    final intValue = int.tryParse(normalized);
    if (intValue != null) return intValue;
    final doubleValue = double.tryParse(normalized);
    if (doubleValue != null) return doubleValue;
    // 日期时间等按字符串保留。
    return value;
  }

  static String _stripComment(String value) {
    var inString = false;
    var quote = '';
    for (var i = 0; i < value.length; i++) {
      final ch = value[i];
      if (inString) {
        if (ch == '\\' && quote == '"') {
          i++;
          continue;
        }
        if (ch == quote) inString = false;
        continue;
      }
      if (ch == '"' || ch == "'") {
        inString = true;
        quote = ch;
      } else if (ch == '#') {
        return value.substring(0, i);
      }
    }
    return value;
  }

  static List<String> _splitTopLevel(String text) {
    final parts = <String>[];
    var buffer = StringBuffer();
    var depth = 0;
    var inString = false;
    var quote = '';
    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (inString) {
        buffer.write(ch);
        if (ch == '\\' && quote == '"' && i + 1 < text.length) {
          buffer.write(text[++i]);
          continue;
        }
        if (ch == quote) inString = false;
        continue;
      }
      if (ch == '"' || ch == "'") {
        inString = true;
        quote = ch;
        buffer.write(ch);
      } else if (ch == '[' || ch == '{') {
        depth++;
        buffer.write(ch);
      } else if (ch == ']' || ch == '}') {
        depth--;
        buffer.write(ch);
      } else if (ch == ',' && depth == 0) {
        parts.add(buffer.toString());
        buffer = StringBuffer();
      } else {
        buffer.write(ch);
      }
    }
    parts.add(buffer.toString());
    return parts;
  }
}
