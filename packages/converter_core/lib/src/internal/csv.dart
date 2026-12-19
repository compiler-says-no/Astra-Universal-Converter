/// RFC 4180 兼容的 CSV 解析与生成，支持引号、换行、分隔符自动识别。

List<List<String>> parseCsv(String input, {String? delimiter}) {
  var text = input;
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  final sep = delimiter ?? _detectDelimiter(text);

  final rows = <List<String>>[];
  var row = <String>[];
  final field = StringBuffer();
  var inQuotes = false;
  var i = 0;

  void endField() {
    row.add(field.toString());
    field.clear();
  }

  void endRow() {
    endField();
    // 末尾空行忽略。
    if (row.length == 1 && row[0].isEmpty) {
      row = <String>[];
      return;
    }
    rows.add(row);
    row = <String>[];
  }

  while (i < text.length) {
    final char = text[i];
    if (inQuotes) {
      if (char == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          field.write('"');
          i += 2;
          continue;
        }
        inQuotes = false;
        i++;
        continue;
      }
      field.write(char);
      i++;
      continue;
    }

    if (char == '"' && field.isEmpty) {
      inQuotes = true;
      i++;
      continue;
    }
    if (char == sep) {
      endField();
      i++;
      continue;
    }
    if (char == '\r') {
      if (i + 1 < text.length && text[i + 1] == '\n') i++;
      endRow();
      i++;
      continue;
    }
    if (char == '\n') {
      endRow();
      i++;
      continue;
    }
    field.write(char);
    i++;
  }

  if (field.isNotEmpty || row.isNotEmpty) endRow();
  return rows;
}

String writeCsv(List<List<String>> rows, {String delimiter = ','}) {
  final buffer = StringBuffer();
  for (final row in rows) {
    for (var i = 0; i < row.length; i++) {
      if (i > 0) buffer.write(delimiter);
      buffer.write(_escapeField(row[i], delimiter));
    }
    buffer.write('\r\n');
  }
  return buffer.toString();
}

String _escapeField(String value, String delimiter) {
  final needsQuote = value.contains(delimiter) ||
      value.contains('"') ||
      value.contains('\n') ||
      value.contains('\r');
  if (!needsQuote) return value;
  return '"${value.replaceAll('"', '""')}"';
}

String _detectDelimiter(String text) {
  final sample = text.length > 8192 ? text.substring(0, 8192) : text;
  final candidates = <String>[',', ';', '\t'];
  var best = ',';
  var bestCount = -1;
  for (final candidate in candidates) {
    final count = sample.split(candidate).length;
    if (count > bestCount) {
      bestCount = count;
      best = candidate;
    }
  }
  return best;
}
