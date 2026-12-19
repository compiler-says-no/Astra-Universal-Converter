import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 尽力而为的 PDF 文本提取器（纯 Dart）。
///
/// 支持：未压缩/Flate 压缩内容流、对象流（ObjStm）、页面树顺序、
/// ToUnicode CMap（含 bfchar/bfrange）、Type0 双字节编码与简单字体。
/// 不还原版面；扫描件（纯图片）提取不到文字。
class PdfTextExtractor {
  static String extract(Uint8List bytes) {
    final raw = latin1.decode(bytes, allowInvalid: true);
    final objects = _parseObjects(raw);
    _expandObjectStreams(objects);

    final pages = _collectPages(objects);
    final buffer = StringBuffer();

    for (var i = 0; i < pages.length; i++) {
      if (i > 0) buffer.write('\n\n');
      final sink = _PlainTextSink();
      _extractPage(objects, pages[i], sink);
      buffer.write(sink.text);
    }

    return _tidy(buffer.toString());
  }

  /// 按页面返回带字号、位置与粗细的文本行，供版面近似重建使用。
  static List<PdfPageText> extractLayout(Uint8List bytes) {
    final raw = latin1.decode(bytes, allowInvalid: true);
    final objects = _parseObjects(raw);
    _expandObjectStreams(objects);

    final pages = _collectPages(objects);
    final result = <PdfPageText>[];
    for (final page in pages) {
      final sink = _LayoutSink();
      _extractPage(objects, page, sink);
      result.add(PdfPageText(sink.toLines()));
    }
    return result;
  }

  /// 提取单页文本：页面自身内容 + 其引用的 Form XObject。
  static void _extractPage(
    Map<int, String> objects,
    int pageNumber,
    _TextSink sink,
  ) {
    final content = _pageContent(pageNumber, objects);
    final pageFonts = _pageFonts(pageNumber, objects);
    if (content.isNotEmpty) {
      _extractText(content, pageFonts, sink);
    }
    _extractForms(objects, pageNumber, pageFonts, sink, _Matrix.identity, 0);
  }

  /// 递归提取 Form XObject 中的文本，并按表单 Matrix 变换坐标。
  ///
  /// 部分 PDF（包括本工具生成的 A4 拆分结果）把正文放进表单 XObject，
  /// 只读取页面内容流会得到空文本。
  static void _extractForms(
    Map<int, String> objects,
    int ownerNumber,
    Map<String, _FontInfo> fallbackFonts,
    _TextSink sink,
    _Matrix parent,
    int depth,
  ) {
    if (depth > 4) return;
    final ownerBody = objects[ownerNumber];
    if (ownerBody == null) return;
    final xobjects = _xObjectDict(_dictPart(ownerBody), objects);
    if (xobjects.isEmpty) return;

    for (final entry in xobjects.entries) {
      final body = objects[entry.value];
      if (body == null) continue;
      final dict = _dictPart(body);
      if (!RegExp(r'/Subtype\s*/Form').hasMatch(dict)) continue;
      final bytes = _streamBytes(body);
      if (bytes == null) continue;
      final content =
          latin1.decode(_decodeStream(dict, bytes), allowInvalid: true);
      if (content.isEmpty) continue;

      final matrix = parent.multiply(_matrixOf(dict));
      final fonts = _fontsFromResources(dict, objects) ?? fallbackFonts;
      _extractText(content, fonts, sink, transform: matrix);
      _extractForms(objects, entry.value, fonts, sink, matrix, depth + 1);
    }
  }

  /// 读取 /Resources 下的 /XObject 名称到对象号的映射。
  static Map<String, int> _xObjectDict(
    String ownerDict,
    Map<int, String> objects,
  ) {
    final resources = _resourcesDict(ownerDict, objects);
    if (resources == null) return const {};
    var xobjectDict = '';
    final ref = _ref(resources, 'XObject');
    if (ref != null) {
      xobjectDict = _dictPart(objects[ref] ?? '');
    } else {
      xobjectDict = _extractInlineDict(resources, 'XObject') ?? '';
    }
    if (xobjectDict.isEmpty) return const {};
    final result = <String, int>{};
    for (final match
        in RegExp(r'/([A-Za-z0-9_.+-]+)\s+(\d+)\s+\d+\s+R').allMatches(xobjectDict)) {
      final number = int.tryParse(match.group(2)!);
      if (number != null) result[match.group(1)!] = number;
    }
    return result;
  }

  static String? _resourcesDict(String ownerDict, Map<int, String> objects) {
    final ref = _ref(ownerDict, 'Resources');
    if (ref != null) {
      final body = objects[ref];
      return body == null ? null : _dictPart(body);
    }
    return _extractInlineDict(ownerDict, 'Resources');
  }

  static _Matrix _matrixOf(String formDict) {
    final match = RegExp(r'/Matrix\s*\[([^\]]*)\]').firstMatch(formDict);
    if (match == null) return _Matrix.identity;
    final values = RegExp(r'-?\d+\.?\d*')
        .allMatches(match.group(1)!)
        .map((m) => double.tryParse(m.group(0)!) ?? 0)
        .toList();
    if (values.length < 6) return _Matrix.identity;
    return _Matrix(values[0], values[1], values[2], values[3], values[4], values[5]);
  }

  // ---------------------------------------------------------------------------
  // 对象解析
  // ---------------------------------------------------------------------------

  static Map<int, String> _parseObjects(String raw) {
    final objects = <int, String>{};
    final pattern = RegExp(r'(\d+)\s+\d+\s+obj\b');
    for (final match in pattern.allMatches(raw)) {
      final number = int.tryParse(match.group(1)!);
      if (number == null) continue;
      final start = match.end;
      var end = raw.indexOf('endobj', start);
      if (end < 0) end = raw.length;
      objects[number] = raw.substring(start, end);
    }
    return objects;
  }

  /// 解压对象流（/Type /ObjStm），把其中的对象合并进对象表。
  static void _expandObjectStreams(Map<int, String> objects) {
    final additions = <int, String>{};
    for (final entry in objects.entries.toList()) {
      final body = entry.value;
      final dict = _dictPart(body);
      if (!RegExp(r'/Type\s*/ObjStm').hasMatch(dict)) continue;
      final stream = _streamBytes(body);
      if (stream == null) continue;
      final text = latin1.decode(_decodeStream(dict, stream), allowInvalid: true);
      final count = int.tryParse(
            RegExp(r'/N\s+(\d+)').firstMatch(dict)?.group(1) ?? '',
          ) ??
          0;
      final first =
          int.tryParse(RegExp(r'/First\s+(\d+)').firstMatch(dict)?.group(1) ?? '');
      if (count <= 0 || first == null) continue;

      final header = text.substring(0, first.clamp(0, text.length));
      final numbers = RegExp(r'\d+')
          .allMatches(header)
          .map((m) => int.tryParse(m.group(0)!))
          .whereType<int>()
          .toList();
      if (numbers.length < count * 2) continue;

      final pairs = <int, int>{};
      for (var i = 0; i + 1 < count * 2; i += 2) {
        pairs[numbers[i]] = numbers[i + 1];
      }
      final ordered = pairs.entries.toList()
        ..sort((a, b) => a.value.compareTo(b.value));
      for (var i = 0; i < ordered.length; i++) {
        final start = (first + ordered[i].value).clamp(0, text.length);
        final end = i + 1 < ordered.length
            ? (first + ordered[i + 1].value).clamp(0, text.length)
            : text.length;
        additions.putIfAbsent(ordered[i].key, () => text.substring(start, end));
      }
    }
    objects.addAll(additions);
  }

  static String _dictPart(String body) {
    final index = body.indexOf('stream');
    return index < 0 ? body : body.substring(0, index);
  }

  static Uint8List? _streamBytes(String body) {
    final streamIndex = body.indexOf('stream');
    if (streamIndex < 0) return null;
    var start = streamIndex + 'stream'.length;
    if (start < body.length && body.codeUnitAt(start) == 13) start++;
    if (start < body.length && body.codeUnitAt(start) == 10) start++;
    final end = body.indexOf('endstream', start);
    final stop = end < 0 ? body.length : end;
    return Uint8List.fromList(latin1.encode(body.substring(start, stop)));
  }

  static Uint8List _decodeStream(String dict, Uint8List data) {
    var result = data;
    if (dict.contains('ASCIIHexDecode')) {
      final text = latin1.decode(result, allowInvalid: true).replaceAll(RegExp(r'\s'), '');
      final hex = text.endsWith('>') ? text.substring(0, text.length - 1) : text;
      final bytes = <int>[];
      for (var i = 0; i + 1 < hex.length; i += 2) {
        bytes.add(int.parse(hex.substring(i, i + 2), radix: 16));
      }
      result = Uint8List.fromList(bytes);
    }
    if (dict.contains('FlateDecode')) {
      try {
        result = Uint8List.fromList(ZLibDecoder().convert(result));
      } catch (_) {
        try {
          result = Uint8List.fromList(ZLibDecoder(raw: true).convert(result));
        } catch (_) {
          // 解压失败时保留原始数据，后续按文本处理。
        }
      }
    }
    return result;
  }

  static int? _ref(String body, String key) {
    final match = RegExp('/$key\\s+(\\d+)\\s+\\d+\\s+R').firstMatch(body);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  // ---------------------------------------------------------------------------
  // 页面与资源
  // ---------------------------------------------------------------------------

  static List<int> _collectPages(Map<int, String> objects) {
    final pageNumbers = <int>[];
    final catalog = objects.entries
        .where((e) => RegExp(r'/Type\s*/Catalog').hasMatch(_dictPart(e.value)))
        .toList();
    if (catalog.isNotEmpty) {
      final root = _ref(_dictPart(catalog.first.value), 'Pages');
      if (root != null) _walkPageTree(root, objects, pageNumbers, {});
    }
    if (pageNumbers.isEmpty) {
      objects.forEach((number, body) {
        if (RegExp(r'/Type\s*/Page\b').hasMatch(_dictPart(body))) {
          pageNumbers.add(number);
        }
      });
    }
    return pageNumbers;
  }

  static void _walkPageTree(
    int number,
    Map<int, String> objects,
    List<int> output,
    Set<int> visited,
  ) {
    if (!visited.add(number)) return;
    final body = objects[number];
    if (body == null) return;
    final dict = _dictPart(body);
    if (RegExp(r'/Type\s*/Page\b').hasMatch(dict)) {
      output.add(number);
      return;
    }
    final kidsMatch = RegExp(r'/Kids\s*\[([^\]]*)\]').firstMatch(dict);
    if (kidsMatch == null) return;
    for (final match in RegExp(r'(\d+)\s+\d+\s+R').allMatches(kidsMatch.group(1)!)) {
      final kid = int.tryParse(match.group(1)!);
      if (kid != null) _walkPageTree(kid, objects, output, visited);
    }
  }

  static String _pageContent(int pageNumber, Map<int, String> objects) {
    final body = objects[pageNumber];
    if (body == null) return '';
    final dict = _dictPart(body);
    final streams = <int>[];
    final direct = _ref(dict, 'Contents');
    if (direct != null) {
      streams.add(direct);
    } else {
      final array = RegExp(r'/Contents\s*\[([^\]]*)\]').firstMatch(dict);
      if (array != null) {
        for (final match in RegExp(r'(\d+)\s+\d+\s+R').allMatches(array.group(1)!)) {
          final ref = int.tryParse(match.group(1)!);
          if (ref != null) streams.add(ref);
        }
      }
    }

    final buffer = StringBuffer();
    for (final ref in streams) {
      final content = _contentStreamText(objects[ref]);
      if (content.isNotEmpty) buffer.writeln(content);
    }
    return buffer.toString();
  }

  static String _contentStreamText(String? body) {
    if (body == null) return '';
    final dict = _dictPart(body);
    final bytes = _streamBytes(body);
    if (bytes == null) return '';
    final decoded = _decodeStream(dict, bytes);
    return latin1.decode(decoded, allowInvalid: true);
  }

  static Map<String, _FontInfo> _pageFonts(int pageNumber, Map<int, String> objects) {
    final pageBody = objects[pageNumber];
    if (pageBody == null) return const {};
    return _fontsFromResources(_dictPart(pageBody), objects) ?? const {};
  }

  /// 解析资源字典中的字体表；没有字体资源时返回 null。
  static Map<String, _FontInfo>? _fontsFromResources(
    String ownerDict,
    Map<int, String> objects,
  ) {
    final resourcesDict = _resourcesDict(ownerDict, objects);
    if (resourcesDict == null || resourcesDict.isEmpty) return null;

    var fontDict = '';
    final fontRef = _ref(resourcesDict, 'Font');
    if (fontRef != null) {
      fontDict = _dictPart(objects[fontRef] ?? '');
    } else {
      fontDict = _extractInlineDict(resourcesDict, 'Font') ?? '';
    }
    if (fontDict.isEmpty) return null;

    final result = <String, _FontInfo>{};
    for (final match in RegExp(r'/([A-Za-z0-9_.+-]+)\s+(\d+)\s+\d+\s+R')
        .allMatches(fontDict)) {
      final name = match.group(1)!;
      final number = int.tryParse(match.group(2)!);
      if (number == null) continue;
      result[name] = _readFont(number, objects);
    }
    return result;
  }

  static String? _extractInlineDict(String source, String key) {
    final match = RegExp('/$key\\s*<<').firstMatch(source);
    if (match == null) return null;
    final start = match.end - 2;
    var depth = 0;
    for (var i = start; i + 1 < source.length; i++) {
      if (source.startsWith('<<', i)) {
        depth++;
        i++;
      } else if (source.startsWith('>>', i)) {
        depth--;
        i++;
        if (depth == 0) return source.substring(start, i + 1);
      }
    }
    return null;
  }

  static _FontInfo _readFont(int number, Map<int, String> objects) {
    final body = objects[number] ?? '';
    final dict = _dictPart(body);
    final type0 = RegExp(r'/Subtype\s*/Type0').hasMatch(dict);
    final baseFont =
        RegExp(r'/BaseFont\s*/([A-Za-z0-9_.+\-]+)').firstMatch(dict)?.group(1) ??
            '';
    final bold = RegExp(
      r'bold|black|heavy|semibold|demi',
      caseSensitive: false,
    ).hasMatch(baseFont);
    final toUnicodeRef = _ref(dict, 'ToUnicode');
    Map<int, String>? mapping;
    var codeWidth = type0 ? 2 : 1;

    if (toUnicodeRef != null) {
      final cmapBody = objects[toUnicodeRef];
      if (cmapBody != null) {
        final cmapDict = _dictPart(cmapBody);
        final bytes = _streamBytes(cmapBody);
        if (bytes != null) {
          final decoded = _decodeStream(cmapDict, bytes);
          final text = latin1.decode(decoded, allowInvalid: true);
          final parsed = _parseCMap(text);
          mapping = parsed.mapping;
          codeWidth = parsed.codeWidth ?? codeWidth;
        }
      }
    }
    return _FontInfo(
      mapping: mapping,
      codeWidth: codeWidth,
      type0: type0,
      bold: bold,
    );
  }

  static _CMap _parseCMap(String text) {
    final mapping = <int, String>{};
    int? codeWidth;

    final space = RegExp(r'begincodespacerange\s*<([0-9A-Fa-f]+)>').firstMatch(text);
    if (space != null) {
      codeWidth = (space.group(1)!.length / 2).ceil();
    }

    for (final section in RegExp(r'beginbfchar([\s\S]*?)endbfchar').allMatches(text)) {
      for (final pair in RegExp(r'<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>')
          .allMatches(section.group(1)!)) {
        final source = int.parse(pair.group(1)!, radix: 16);
        mapping[source] = _utf16HexToString(pair.group(2)!);
        codeWidth ??= (pair.group(1)!.length / 2).ceil();
      }
    }

    for (final section in RegExp(r'beginbfrange([\s\S]*?)endbfrange').allMatches(text)) {
      final content = section.group(1)!;
      // <lo> <hi> <dst>
      for (final range in RegExp(r'<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>')
          .allMatches(content)) {
        final low = int.parse(range.group(1)!, radix: 16);
        final high = int.parse(range.group(2)!, radix: 16);
        final dstHex = range.group(3)!;
        codeWidth ??= (range.group(1)!.length / 2).ceil();
        for (var code = low; code <= high && code - low < 65535; code++) {
          mapping[code] = _incrementUtf16(dstHex, code - low);
        }
      }
      // <lo> <hi> [<dst1> <dst2> ...]
      for (final range in RegExp(r'<([0-9A-Fa-f]+)>\s*<([0-9A-Fa-f]+)>\s*\[([^\]]*)\]')
          .allMatches(content)) {
        final low = int.parse(range.group(1)!, radix: 16);
        final destinations = RegExp(r'<([0-9A-Fa-f]+)>')
            .allMatches(range.group(3)!)
            .map((m) => m.group(1)!)
            .toList();
        codeWidth ??= (range.group(1)!.length / 2).ceil();
        for (var i = 0; i < destinations.length; i++) {
          mapping[low + i] = _utf16HexToString(destinations[i]);
        }
      }
    }
    return _CMap(mapping, codeWidth);
  }

  static String _utf16HexToString(String hex) {
    final bytes = <int>[];
    for (var i = 0; i + 1 < hex.length; i += 2) {
      bytes.add(int.parse(hex.substring(i, i + 2), radix: 16));
    }
    final units = <int>[];
    for (var i = 0; i + 1 < bytes.length; i += 2) {
      units.add((bytes[i] << 8) | bytes[i + 1]);
    }
    if (units.isEmpty) {
      return bytes.isEmpty ? '' : String.fromCharCode(bytes.first);
    }
    return String.fromCharCodes(units);
  }

  static String _incrementUtf16(String hex, int offset) {
    final bytes = <int>[];
    for (var i = 0; i + 1 < hex.length; i += 2) {
      bytes.add(int.parse(hex.substring(i, i + 2), radix: 16));
    }
    if (bytes.isEmpty) return '';
    var value = 0;
    for (final byte in bytes) {
      value = (value << 8) | byte;
    }
    value += offset;
    final digits = bytes.length * 2;
    final hexValue = value.toRadixString(16).padLeft(digits, '0');
    return _utf16HexToString(hexValue);
  }

  // ---------------------------------------------------------------------------
  // 内容流文本算子
  // ---------------------------------------------------------------------------

  static void _extractText(
    String content,
    Map<String, _FontInfo> fonts,
    _TextSink sink, {
    _Matrix transform = _Matrix.identity,
  }) {
    final operands = <Object>[];
    _FontInfo? font;
    var fontSize = 10.0;
    var lineX = 0.0;
    var lineY = 0.0;

    void show(String text) {
      if (text.isEmpty) return;
      final point = transform.apply(lineX, lineY);
      sink.write(
        text,
        fontSize: fontSize * transform.scale,
        x: point.$1,
        y: point.$2,
        bold: font?.bold ?? false,
      );
    }

    String decodeString(String raw) {
      final bytes = raw.codeUnits.map((c) => c & 0xFF).toList();
      if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
        return _utf16HexToString(
          bytes.sublist(2).map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
        );
      }
      if (font?.mapping == null) {
        return latin1.decode(bytes, allowInvalid: true);
      }
      final info = font!;
      final buffer = StringBuffer();
      final width = info.codeWidth.clamp(1, 4);
      for (var i = 0; i < bytes.length; i += width) {
        var code = 0;
        for (var j = 0; j < width && i + j < bytes.length; j++) {
          code = (code << 8) | bytes[i + j];
        }
        final mapped = info.mapping![code];
        if (mapped != null) {
          buffer.write(mapped);
        } else if (info.type0) {
          // CID 无 ToUnicode 映射时无法可靠还原，跳过。
          continue;
        } else {
          buffer.write(String.fromCharCode(code & 0xFF));
        }
      }
      return buffer.toString();
    }

    var i = 0;
    while (i < content.length) {
      final char = content[i];
      if (char == '%') {
        final end = content.indexOf('\n', i);
        i = end < 0 ? content.length : end + 1;
        continue;
      }
      if (char.trim().isEmpty) {
        i++;
        continue;
      }

      if (char == '(') {
        final parsed = _readLiteralString(content, i);
        operands.add(parsed.$1);
        i = parsed.$2;
        continue;
      }
      if (char == '<' && i + 1 < content.length && content[i + 1] != '<') {
        final end = content.indexOf('>', i + 1);
        if (end < 0) break;
        final hex = content.substring(i + 1, end).replaceAll(RegExp(r'\s'), '');
        final bytes = <int>[];
        for (var k = 0; k + 1 < hex.length; k += 2) {
          final value = int.tryParse(hex.substring(k, k + 2), radix: 16);
          if (value != null) bytes.add(value);
        }
        if (hex.length.isOdd) {
          final value = int.tryParse('${hex[hex.length - 1]}0', radix: 16);
          if (value != null) bytes.add(value);
        }
        operands.add(latin1.decode(bytes, allowInvalid: true));
        i = end + 1;
        continue;
      }
      if (char == '[') {
        final end = _matchingBracket(content, i);
        final inner = content.substring(i + 1, end);
        operands.add(_parseArray(inner));
        i = end + 1;
        continue;
      }
      if (char == '/') {
        var end = i + 1;
        while (end < content.length && !_isDelimiter(content[end])) {
          end++;
        }
        operands.add('/${content.substring(i + 1, end)}');
        i = end;
        continue;
      }
      if (char == ']' || char == ')' || char == '>') {
        i++;
        continue;
      }

      // 数字或操作符
      var end = i;
      while (end < content.length && !_isDelimiter(content[end])) {
        end++;
      }
      final token = content.substring(i, end);
      // 遇到 << 等分隔符时确保前进，避免在字典/属性列表上死循环。
      i = end == i ? i + 1 : end;

      final number = double.tryParse(token);
      if (number != null) {
        operands.add(number);
        continue;
      }

      switch (token) {
        case 'BI':
          // 跳过内联图片的二进制数据。
          final ei = content.indexOf('EI', i);
          i = ei < 0 ? content.length : ei + 2;
          operands.clear();
        case 'Tf':
          if (operands.length >= 2) {
            final name = operands[operands.length - 2];
            final size = operands.last;
            if (name is String) {
              font = fonts[name.startsWith('/') ? name.substring(1) : name];
            }
            if (size is double) fontSize = size.abs();
          }
          operands.clear();
        case 'Tj':
          if (operands.isNotEmpty && operands.last is String) {
            show(decodeString(operands.last as String));
          }
          operands.clear();
        case 'TJ':
          if (operands.isNotEmpty && operands.last is List<Object?>) {
            final buffer = StringBuffer();
            for (final item in operands.last as List<Object?>) {
              if (item is String) {
                buffer.write(decodeString(item));
              } else if (item is double &&
                  item < -120 &&
                  !buffer.toString().endsWith(' ')) {
                buffer.write(' ');
              }
            }
            show(buffer.toString());
          }
          operands.clear();
        case "'":
          sink.newline();
          if (operands.isNotEmpty && operands.last is String) {
            show(decodeString(operands.last as String));
          }
          operands.clear();
        case '"':
          sink.newline();
          if (operands.isNotEmpty && operands.last is String) {
            show(decodeString(operands.last as String));
          }
          operands.clear();
        case 'Td' || 'TD':
          if (operands.length >= 2) {
            final tx = operands[operands.length - 2];
            final ty = operands.last;
            if (tx is double) lineX += tx;
            if (ty is double) lineY += ty;
          }
          operands.clear();
        case 'Tm':
          if (operands.length >= 6) {
            final e = operands[operands.length - 2];
            final f = operands.last;
            if (e is double) lineX = e;
            if (f is double) lineY = f;
          }
          operands.clear();
        case 'T*':
          lineY -= fontSize * 1.2;
          operands.clear();
        case 'BT':
          lineX = 0;
          lineY = 0;
          operands.clear();
        case 'ET':
          operands.clear();
        default:
          operands.clear();
      }
    }
  }

  static List<Object?> _parseArray(String inner) {
    final result = <Object?>[];
    var i = 0;
    while (i < inner.length) {
      final char = inner[i];
      if (char.trim().isEmpty) {
        i++;
        continue;
      }
      if (char == '(') {
        final parsed = _readLiteralString(inner, i);
        result.add(parsed.$1);
        i = parsed.$2;
        continue;
      }
      if (char == '<') {
        final end = inner.indexOf('>', i + 1);
        if (end < 0) break;
        final hex = inner.substring(i + 1, end).replaceAll(RegExp(r'\s'), '');
        final bytes = <int>[];
        for (var k = 0; k + 1 < hex.length; k += 2) {
          final value = int.tryParse(hex.substring(k, k + 2), radix: 16);
          if (value != null) bytes.add(value);
        }
        result.add(latin1.decode(bytes, allowInvalid: true));
        i = end + 1;
        continue;
      }
      var end = i;
      while (end < inner.length && !_isDelimiter(inner[end])) {
        end++;
      }
      final token = inner.substring(i, end);
      i = end == i ? i + 1 : end;
      final number = double.tryParse(token);
      if (number != null) result.add(number);
    }
    return result;
  }

  static (String, int) _readLiteralString(String source, int start) {
    final buffer = <int>[];
    var i = start + 1;
    var depth = 1;
    while (i < source.length) {
      final char = source[i];
      if (char == '\\') {
        i++;
        if (i >= source.length) break;
        final escape = source[i];
        switch (escape) {
          case 'n':
            buffer.add(10);
          case 'r':
            buffer.add(13);
          case 't':
            buffer.add(9);
          case 'b':
            buffer.add(8);
          case 'f':
            buffer.add(12);
          case '(' || ')' || '\\':
            buffer.add(escape.codeUnitAt(0));
          case '\r':
            if (i + 1 < source.length && source[i + 1] == '\n') i++;
          case '\n':
            break;
          default:
            if (RegExp(r'[0-7]').hasMatch(escape)) {
              var octal = escape;
              var count = 0;
              while (count < 2 &&
                  i + 1 < source.length &&
                  RegExp(r'[0-7]').hasMatch(source[i + 1])) {
                i++;
                octal += source[i];
                count++;
              }
              buffer.add(int.parse(octal, radix: 8) & 0xFF);
            } else {
              buffer.add(escape.codeUnitAt(0) & 0xFF);
            }
        }
        i++;
        continue;
      }
      if (char == '(') {
        depth++;
        buffer.add(char.codeUnitAt(0));
        i++;
        continue;
      }
      if (char == ')') {
        depth--;
        if (depth == 0) {
          i++;
          break;
        }
        buffer.add(char.codeUnitAt(0));
        i++;
        continue;
      }
      buffer.add(char.codeUnitAt(0) & 0xFF);
      i++;
    }
    return (latin1.decode(buffer, allowInvalid: true), i);
  }

  static int _matchingBracket(String source, int start) {
    var depth = 0;
    var inString = false;
    for (var i = start; i < source.length; i++) {
      final char = source[i];
      if (inString) {
        if (char == '\\') {
          i++;
        } else if (char == ')') {
          inString = false;
        }
        continue;
      }
      if (char == '(') {
        inString = true;
      } else if (char == '[') {
        depth++;
      } else if (char == ']') {
        depth--;
        if (depth == 0) return i;
      }
    }
    return source.length;
  }

  static bool _isDelimiter(String char) {
    return char == ' ' ||
        char == '\n' ||
        char == '\r' ||
        char == '\t' ||
        char == '(' ||
        char == ')' ||
        char == '<' ||
        char == '>' ||
        char == '[' ||
        char == ']' ||
        char == '{' ||
        char == '}' ||
        char == '/' ||
        char == '%';
  }

  static double _estimateWidth(String text, double fontSize) {
    var width = 0.0;
    for (final rune in text.runes) {
      width += (rune >= 0x2E80) ? fontSize : fontSize * 0.5;
    }
    return width;
  }

  static String _tidy(String text) {
    var result = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    result = result.replaceAll(RegExp(r'[ \t]+\n'), '\n');
    result = result.replaceAll(RegExp(r'\n{3,}'), '\n\n');
    return result.trim();
  }
}

class _FontInfo {
  _FontInfo({
    required this.mapping,
    required this.codeWidth,
    required this.type0,
    this.bold = false,
  });

  final Map<int, String>? mapping;
  final int codeWidth;
  final bool type0;
  final bool bold;
}

/// 2D 仿射变换（PDF 的 [a b c d e f] 矩阵）。
class _Matrix {
  const _Matrix(this.a, this.b, this.c, this.d, this.e, this.f);

  static const identity = _Matrix(1, 0, 0, 1, 0, 0);

  final double a;
  final double b;
  final double c;
  final double d;
  final double e;
  final double f;

  double get scale {
    final determinant = a * d - b * c;
    final value = determinant.abs();
    return value <= 0 ? 1 : (value < 1e-9 ? 1 : _sqrt(value));
  }

  (double, double) apply(double x, double y) =>
      (a * x + c * y + e, b * x + d * y + f);

  _Matrix multiply(_Matrix other) => _Matrix(
        a * other.a + c * other.b,
        b * other.a + d * other.b,
        a * other.c + c * other.d,
        b * other.c + d * other.d,
        a * other.e + c * other.f + e,
        b * other.e + d * other.f + f,
      );

  static double _sqrt(double value) {
    var guess = value;
    for (var i = 0; i < 20; i++) {
      guess = (guess + value / guess) / 2;
    }
    return guess;
  }
}

/// 带位置信息的文本行。
class PdfTextLine {
  const PdfTextLine(
    this.text, {
    required this.fontSize,
    required this.x,
    required this.y,
    this.bold = false,
  });

  final String text;
  final double fontSize;

  /// 起始横向坐标（PDF 用户单位）。
  final double x;

  /// 基线纵向坐标（PDF 原点在左下角）。
  final double y;

  final bool bold;
}

/// 单页的文本行集合。
class PdfPageText {
  PdfPageText(this.lines);

  final List<PdfTextLine> lines;
}

/// 文本算子输出目标：纯文本或带位置的版面行。
abstract class _TextSink {
  void write(
    String text, {
    required double fontSize,
    required double x,
    required double y,
    required bool bold,
  });

  void newline();
}

class _PlainTextSink extends _TextSink {
  final StringBuffer _buffer = StringBuffer();
  double? _lastY;
  double? _lastEndX;

  String get text => _buffer.toString();

  @override
  void write(
    String text, {
    required double fontSize,
    required double x,
    required double y,
    required bool bold,
  }) {
    if (_lastY != null && (y - _lastY!).abs() > fontSize * 0.5) {
      _buffer.write('\n');
    } else if (_lastEndX != null) {
      final gap = x - _lastEndX!;
      if (gap > fontSize * 0.45 && gap < fontSize * 4) {
        _buffer.write(' ');
      }
    }
    _buffer.write(text);
    _lastY = y;
    _lastEndX = x + PdfTextExtractor._estimateWidth(text, fontSize);
  }

  @override
  void newline() => _buffer.write('\n');
}

class _LayoutSink extends _TextSink {
  final List<PdfTextLine> _lines = [];
  StringBuffer? _current;
  double _fontSize = 10;
  double _x = 0;
  double _y = 0;
  double _endX = 0;
  bool _bold = false;

  @override
  void write(
    String text, {
    required double fontSize,
    required double x,
    required double y,
    required bool bold,
  }) {
    final current = _current;
    final sameLine = current != null &&
        (y - _y).abs() <= fontSize * 0.6 &&
        x >= _endX - fontSize * 1.5;
    if (sameLine) {
      final gap = x - _endX;
      if (gap > fontSize * 0.6 && gap < fontSize * 6) current.write(' ');
      current.write(text);
      if (bold) _bold = true;
    } else {
      _flush();
      _current = StringBuffer(text);
      _fontSize = fontSize;
      _x = x;
      _y = y;
      _bold = bold;
    }
    _endX = x + PdfTextExtractor._estimateWidth(text, fontSize);
  }

  @override
  void newline() => _flush();

  void _flush() {
    final current = _current;
    if (current != null) {
      final text = current.toString().trim();
      if (text.isNotEmpty) {
        _lines.add(
          PdfTextLine(text, fontSize: _fontSize, x: _x, y: _y, bold: _bold),
        );
      }
    }
    _current = null;
  }

  List<PdfTextLine> toLines() {
    _flush();
    return _lines;
  }
}

class _CMap {
  _CMap(this.mapping, this.codeWidth);
  final Map<int, String> mapping;
  final int? codeWidth;
}
