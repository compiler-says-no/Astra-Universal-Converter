import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// 页面范围（1-based，闭区间）。
class PdfPageRange {
  const PdfPageRange(this.start, this.end);

  final int start;
  final int end;
}

/// A3→A4 单页拆分参考，坐标均为 PDF 用户单位。
class PdfA4Guide {
  const PdfA4Guide(this.split, {this.top, this.bottom});

  /// 左右分页线（中缝）。
  final double split;

  /// 内容上/下边界；为空表示保留纸张边缘，仅做等比缩放。
  final double? top;
  final double? bottom;
}

/// PDF 工具操作失败时抛出的异常。
class PdfToolException implements Exception {
  PdfToolException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// PDF 工具箱：页数统计、合并、拆分与旋转。
///
/// 纯 Dart 实现：自行解析 PDF 对象（含对象流 ObjStm），按页面树收集页面并
/// 重写引用闭包，最终生成经典 xref 表的新 PDF。不依赖网络、系统命令或字体文件。
class PdfTools {
  /// 返回页数；解析失败抛 [PdfToolException]。
  static int pageCount(Uint8List pdf) => _PdfDocument.parse(pdf).pages.length;

  /// 按给定顺序合并多个 PDF，返回新 PDF 字节。
  static Uint8List merge(List<Uint8List> documents) {
    if (documents.isEmpty) {
      throw PdfToolException('没有可合并的 PDF 文档');
    }
    final builder = _PdfBuilder();
    final pages = <_PdfRef>[];
    for (final bytes in documents) {
      final document = _PdfDocument.parse(bytes);
      for (final page in document.pages) {
        final number = builder.copyPage(document, page);
        pages.add(_PdfRef(number, 0));
      }
    }
    return builder.finish(pages);
  }

  /// 每页拆成一个独立 PDF，按原顺序返回。
  static List<Uint8List> splitEveryPage(Uint8List pdf) {
    final document = _PdfDocument.parse(pdf);
    return [
      for (final page in document.pages) _build(document, [page]),
    ];
  }

  /// 按范围拆分，每个范围输出一个 PDF；范围越界/倒置抛 [PdfToolException]。
  static List<Uint8List> split(Uint8List pdf, List<PdfPageRange> ranges) {
    final document = _PdfDocument.parse(pdf);
    final count = document.pages.length;
    for (final range in ranges) {
      if (range.start < 1 ||
          range.end < range.start ||
          range.end > count) {
        throw PdfToolException(
          '页面范围 ${range.start}-${range.end} 无效（共 $count 页）',
        );
      }
    }
    return [
      for (final range in ranges)
        _build(document, [
          for (var index = range.start; index <= range.end; index++)
            document.pages[index - 1],
        ]),
    ];
  }

  /// 按页码范围提取并合并为一个 PDF（保持给定顺序，可重复选页）。
  static Uint8List extract(Uint8List pdf, List<PdfPageRange> ranges) {
    final document = _PdfDocument.parse(pdf);
    final count = document.pages.length;
    final pages = <_Page>[];
    for (final range in ranges) {
      if (range.start < 1 || range.end < range.start || range.end > count) {
        throw PdfToolException(
          '页面范围 ${range.start}-${range.end} 无效（共 $count 页）',
        );
      }
      for (var index = range.start; index <= range.end; index++) {
        pages.add(document.pages[index - 1]);
      }
    }
    if (pages.isEmpty) {
      throw PdfToolException('没有可提取的页面');
    }
    return _build(document, pages);
  }

  /// 每 N 页拆成一个 PDF。
  static List<Uint8List> splitEveryNPages(Uint8List pdf, int pagesPerPart) {
    if (pagesPerPart < 1) {
      throw PdfToolException('每份页数必须大于 0');
    }
    final document = _PdfDocument.parse(pdf);
    final count = document.pages.length;
    if (count == 0) {
      throw PdfToolException('PDF 没有页面');
    }
    final result = <Uint8List>[];
    for (var start = 0; start < count; start += pagesPerPart) {
      final end = (start + pagesPerPart).clamp(0, count);
      result.add(_build(document, document.pages.sublist(start, end)));
    }
    return result;
  }

  /// 等分成若干份（页数尽量平均，前面的份数多 1 页）。
  static List<Uint8List> splitIntoParts(Uint8List pdf, int parts) {
    final document = _PdfDocument.parse(pdf);
    final count = document.pages.length;
    if (parts < 1) {
      throw PdfToolException('拆分份数必须大于 0');
    }
    if (parts > count) {
      throw PdfToolException('拆分份数 $parts 超过总页数 $count');
    }
    final base = count ~/ parts;
    final remainder = count % parts;
    final result = <Uint8List>[];
    var offset = 0;
    for (var part = 0; part < parts; part++) {
      final size = base + (part < remainder ? 1 : 0);
      result.add(_build(document, document.pages.sublist(offset, offset + size)));
      offset += size;
    }
    return result;
  }

  /// 旋转指定页面（1-based 页号集合；空集合表示全部页面），degrees 只允许 90/180/270。
  static Uint8List rotate(
    Uint8List pdf, {
    Set<int> pages = const {},
    int degrees = 90,
  }) {
    if (degrees != 90 && degrees != 180 && degrees != 270) {
      throw PdfToolException('旋转角度只支持 90/180/270 度');
    }
    final document = _PdfDocument.parse(pdf);
    final count = document.pages.length;

    final selected = <int>{};
    if (pages.isEmpty) {
      for (var index = 1; index <= count; index++) {
        selected.add(index);
      }
    } else {
      for (final page in pages) {
        if (page < 1 || page > count) {
          throw PdfToolException('页码 $page 无效（共 $count 页）');
        }
        selected.add(page);
      }
    }

    final builder = _PdfBuilder();
    final references = <_PdfRef>[];
    for (var index = 0; index < count; index++) {
      final page = document.pages[index];
      final rotateBy = selected.contains(index + 1) ? degrees : 0;
      references.add(_PdfRef(builder.copyPage(document, page, rotateBy: rotateBy), 0));
    }
    return builder.finish(references);
  }

  /// A3 试卷转 A4。
  ///
  /// 横向页面拆成左右两页，左页在前；其余页面保留为一页。[guides] 可提供按
  /// 真实文字位置计算的中缝与内容上下边界（键为页码，从 0 开始），用于非标准
  /// 尺寸、装订线偏移的试卷：中缝避免切字，上下边界去掉多余留白让内容更大。
  ///
  /// 输出统一为 A4，并自动比较纵向/横向哪种能让内容更大；内容等比缩放居中，
  /// 不重新渲染，文字仍可选择、复制。
  static Uint8List a3ToA4(
    Uint8List pdf, {
    Map<int, PdfA4Guide> guides = const {},
  }) {
    final document = _PdfDocument.parse(pdf);
    final plans = <_A4Plan>[];

    for (var index = 0; index < document.pages.length; index++) {
      final page = document.pages[index];
      final mediaBox = _PdfRect.resolve(document, page.effective['MediaBox']);
      final rotation = _resolveInt(document, page.effective['Rotate']) ?? 0;
      if (mediaBox == null ||
          mediaBox.width <= 0 ||
          mediaBox.height <= 0 ||
          rotation % 180 != 0) {
        // 缺少页面尺寸或带 90/270 度旋转的页面不做猜测，原样保留。
        plans.add(_A4Plan(page, 'keep', null));
        continue;
      }

      if (mediaBox.width > mediaBox.height) {
        var split = mediaBox.left + mediaBox.width / 2;
        var top = mediaBox.top;
        var bottom = mediaBox.bottom;
        final guide = guides[index];
        if (guide != null) {
          split = guide.split.clamp(mediaBox.left, mediaBox.right);
          final guideTop = guide.top?.clamp(mediaBox.bottom, mediaBox.top);
          final guideBottom = guide.bottom?.clamp(mediaBox.bottom, mediaBox.top);
          if (guideTop != null &&
              guideBottom != null &&
              guideTop - guideBottom > mediaBox.height * 0.5) {
            top = guideTop;
            bottom = guideBottom;
          }
        }
        // 中缝明显偏离时退化成几何中线，避免裁掉大半页内容。
        if (split - mediaBox.left < mediaBox.width * 0.2 ||
            mediaBox.right - split < mediaBox.width * 0.2) {
          split = mediaBox.left + mediaBox.width / 2;
        }
        plans.add(_A4Plan(
          page,
          'a4-left',
          _PdfRect(mediaBox.left, bottom, split, top),
        ));
        plans.add(_A4Plan(
          page,
          'a4-right',
          _PdfRect(split, bottom, mediaBox.right, top),
        ));
      } else {
        plans.add(_A4Plan(page, 'a4', mediaBox));
      }
    }

    const portraitWidth = 595.2756;
    const portraitHeight = 841.8898;
    final portraitScale = _minFitScale(plans, portraitWidth, portraitHeight);
    final landscapeScale = _minFitScale(plans, portraitHeight, portraitWidth);
    // 只有横向能明显放大内容时才改变常见的 A4 纵向输出习惯。
    final landscape = landscapeScale > portraitScale * 1.02;
    final targetWidth = landscape ? portraitHeight : portraitWidth;
    final targetHeight = landscape ? portraitWidth : portraitHeight;

    final builder = _PdfBuilder();
    final references = <_PdfRef>[];
    for (final plan in plans) {
      final rect = plan.rect;
      references.add(_PdfRef(
        rect == null
            ? builder.copyPage(document, plan.page)
            : builder.copyPage(
                document,
                plan.page,
                variant: plan.variant,
                sourceRect: rect,
                targetWidth: targetWidth,
                targetHeight: targetHeight,
              ),
        0,
      ));
    }
    return builder.finish(references);
  }

  static double _minFitScale(
    List<_A4Plan> plans,
    double width,
    double height,
  ) {
    var result = double.infinity;
    for (final plan in plans) {
      final rect = plan.rect;
      if (rect == null || rect.width <= 0 || rect.height <= 0) continue;
      result = math.min(
        result,
        math.min(width / rect.width, height / rect.height),
      );
    }
    return result.isFinite ? result : 1;
  }

  static int? _resolveInt(_PdfDocument document, Object? value) {
    if (value is _PdfRef) value = document.objects[value.number];
    if (value is num) return value.toInt();
    return null;
  }

  static Uint8List _build(_PdfDocument document, List<_Page> pages) {
    final builder = _PdfBuilder();
    final references = <_PdfRef>[];
    for (final page in pages) {
      references.add(_PdfRef(builder.copyPage(document, page), 0));
    }
    return builder.finish(references);
  }
}

class _A4Plan {
  const _A4Plan(this.page, this.variant, this.rect);

  final _Page page;
  final String variant;
  final _PdfRect? rect;
}

// ---------------------------------------------------------------------------
// 对象模型
// ---------------------------------------------------------------------------

class _PdfName {
  const _PdfName(this.name);

  final String name;
}

class _PdfString {
  const _PdfString(this.bytes);

  final Uint8List bytes;
}

class _PdfRef {
  const _PdfRef(this.number, this.generation);

  final int number;
  final int generation;
}

class _PdfArray {
  _PdfArray(this.items);

  final List<Object?> items;
}

class _PdfDict {
  _PdfDict([Map<String, Object?>? entries])
      : entries = entries ?? <String, Object?>{};

  final Map<String, Object?> entries;
}

class _PdfStream {
  _PdfStream(this.dict, this.data);

  final _PdfDict dict;
  final Uint8List data;
}

/// 重写引用时表示“丢弃该条目”（指向不存在的对象等）。
class _DropValue {
  const _DropValue();
}

const _dropValue = _DropValue();

class _Page {
  _Page(this.number, this.effective);

  final int number;

  /// 页面自身字典与从父 Pages 继承的属性合并结果。
  final Map<String, Object?> effective;
}

/// PDF 用户空间矩形（pt）。
class _PdfRect {
  const _PdfRect(this.left, this.bottom, this.right, this.top);

  final double left;
  final double bottom;
  final double right;
  final double top;

  double get width => right - left;
  double get height => top - bottom;

  /// 解析 MediaBox/CropBox，支持间接数组与间接数字。
  static _PdfRect? resolve(_PdfDocument document, Object? value) {
    if (value is _PdfRef) value = document.objects[value.number];
    if (value is! _PdfArray || value.items.length < 4) return null;
    final numbers = <double>[];
    for (var index = 0; index < 4; index++) {
      var item = value.items[index];
      if (item is _PdfRef) item = document.objects[item.number];
      if (item is! num) return null;
      numbers.add(item.toDouble());
    }
    return _PdfRect(numbers[0], numbers[1], numbers[2], numbers[3]);
  }
}

// ---------------------------------------------------------------------------
// 文档解析
// ---------------------------------------------------------------------------

class _PdfDocument {
  _PdfDocument._(this.id, this.objects, this.pages);

  static int _nextId = 1;

  final int id;
  final Map<int, Object?> objects;
  final List<_Page> pages;

  static _PdfDocument parse(Uint8List pdf) {
    if (pdf.length < 8) {
      throw PdfToolException('PDF 数据为空或过短');
    }
    final head = latin1.decode(
      pdf.sublist(0, math.min(pdf.length, 1024)),
      allowInvalid: true,
    );
    if (!head.contains('%PDF-')) {
      throw PdfToolException('不是有效的 PDF 文件');
    }
    final text = latin1.decode(pdf, allowInvalid: true);
    if (RegExp(r'/Encrypt\s*(\d+\s+\d+\s+R|<<)').hasMatch(text)) {
      throw PdfToolException('暂不支持加密的 PDF 文件');
    }

    final objects = _scanObjects(text, pdf);
    _expandObjectStreams(objects);
    final pages = _collectPages(objects);
    if (pages.isEmpty) {
      throw PdfToolException('PDF 中没有可读取的页面');
    }
    return _PdfDocument._(_nextId++, objects, pages);
  }

  /// 顺序扫描 `N G obj`，解析对象体；跳过 stream 内部误命中的伪对象。
  static Map<int, Object?> _scanObjects(String text, Uint8List bytes) {
    final objects = <int, Object?>{};
    final parser = _Parser(text, bytes);
    final pattern = RegExp(
      r'(?<![0-9])(\d{1,10})[\s\x00]+(\d{1,5})[\s\x00]+obj\b',
    );
    var consumedUntil = 0;
    for (final match in pattern.allMatches(text)) {
      if (match.start < consumedUntil) continue;
      final number = int.tryParse(match.group(1)!);
      if (number == null) continue;
      parser.pos = match.end;
      try {
        objects[number] = parser.parseIndirectObject();
        consumedUntil = parser.pos;
      } catch (_) {
        consumedUntil = match.end;
      }
    }
    return objects;
  }

  /// 解压 /Type /ObjStm 对象流，把其中的对象合并进对象表。
  static void _expandObjectStreams(Map<int, Object?> objects) {
    final additions = <int, Object?>{};
    for (final entry in objects.entries.toList()) {
      final value = entry.value;
      if (value is! _PdfStream) continue;
      if (!_isName(value.dict.entries['Type'], 'ObjStm')) continue;

      final decoded = _decodeStream(value.dict, value.data);
      if (decoded == null) continue;
      final content = latin1.decode(decoded, allowInvalid: true);

      final first = _integerOf(value.dict.entries['First']);
      final count = _integerOf(value.dict.entries['N']);
      if (first == null ||
          count == null ||
          count <= 0 ||
          first < 0 ||
          first > content.length) {
        continue;
      }

      final numbers = <int>[];
      for (final match in RegExp(r'\d+').allMatches(content.substring(0, first))) {
        final number = int.tryParse(match.group(0)!);
        if (number != null) numbers.add(number);
      }
      if (numbers.length < count * 2) continue;

      final parser = _Parser(content, decoded);
      for (var index = 0; index < count; index++) {
        final objectNumber = numbers[index * 2];
        final offset = numbers[index * 2 + 1];
        final start = first + offset;
        if (start < 0 || start >= content.length) continue;
        parser.pos = start;
        try {
          final parsed = parser.parseValue();
          additions.putIfAbsent(objectNumber, () => parsed);
        } catch (_) {
          // 单个对象损坏时跳过，保留其余对象。
        }
      }
    }
    additions.forEach((number, value) {
      objects.putIfAbsent(number, () => value);
    });
  }

  static Uint8List? _decodeStream(_PdfDict dict, Uint8List data) {
    final filters = <String>[];
    final filter = dict.entries['Filter'];
    if (filter is _PdfName) {
      filters.add(filter.name);
    } else if (filter is _PdfArray) {
      for (final item in filter.items) {
        if (item is _PdfName) filters.add(item.name);
      }
    }

    var result = data;
    for (final name in filters) {
      switch (name) {
        case 'FlateDecode' || 'Fl':
          try {
            result = ZLibDecoder().decodeBytes(result);
          } catch (_) {
            try {
              result = ZLibDecoder().decodeBytes(result, raw: true);
            } catch (_) {
              try {
                result = Inflate(result).getBytes();
              } catch (_) {
                return null;
              }
            }
          }
        case 'ASCIIHexDecode' || 'AHx':
          final decoded = _decodeAsciiHex(result);
          if (decoded == null) return null;
          result = decoded;
        case 'ASCII85Decode' || 'A85':
          final decoded = _decodeAscii85(result);
          if (decoded == null) return null;
          result = decoded;
        case 'RunLengthDecode' || 'RL':
          final decoded = _decodeRunLength(result);
          if (decoded == null) return null;
          result = decoded;
        default:
          return null;
      }
    }
    return result;
  }

  static Uint8List? _decodeAsciiHex(Uint8List data) {
    final digits = StringBuffer();
    for (final code in data) {
      if (code == 0x3E) break;
      if (_isWhitespace(code)) continue;
      if (!_isHexDigit(code)) return null;
      digits.writeCharCode(code);
    }
    var hex = digits.toString();
    if (hex.length.isOdd) hex += '0';
    final bytes = Uint8List(hex.length ~/ 2);
    for (var index = 0; index < bytes.length; index++) {
      bytes[index] =
          int.parse(hex.substring(index * 2, index * 2 + 2), radix: 16);
    }
    return bytes;
  }

  static Uint8List? _decodeAscii85(Uint8List data) {
    final output = <int>[];
    final group = <int>[];
    var index = 0;
    if (data.length >= 2 && data[0] == 0x3C && data[1] == 0x7E) index = 2;
    for (; index < data.length; index++) {
      final code = data[index];
      if (code == 0x7E) break;
      if (_isWhitespace(code)) continue;
      if (code == 0x7A && group.isEmpty) {
        output.addAll(const [0, 0, 0, 0]);
        continue;
      }
      if (code < 0x21 || code > 0x75) return null;
      group.add(code - 0x21);
      if (group.length == 5) {
        var value = 0;
        for (final digit in group) {
          value = value * 85 + digit;
        }
        output
          ..add((value >> 24) & 0xFF)
          ..add((value >> 16) & 0xFF)
          ..add((value >> 8) & 0xFF)
          ..add(value & 0xFF);
        group.clear();
      }
    }
    if (group.isNotEmpty) {
      final count = group.length;
      while (group.length < 5) {
        group.add(84);
      }
      var value = 0;
      for (final digit in group) {
        value = value * 85 + digit;
      }
      final bytes = [
        (value >> 24) & 0xFF,
        (value >> 16) & 0xFF,
        (value >> 8) & 0xFF,
        value & 0xFF,
      ];
      output.addAll(bytes.take(count - 1));
    }
    return Uint8List.fromList(output);
  }

  static Uint8List? _decodeRunLength(Uint8List data) {
    final output = <int>[];
    var index = 0;
    while (index < data.length) {
      final length = data[index++];
      if (length == 128) break;
      if (length < 128) {
        final count = length + 1;
        if (index + count > data.length) return null;
        output.addAll(data.sublist(index, index + count));
        index += count;
      } else {
        final count = 257 - length;
        if (index >= data.length) return null;
        final byte = data[index++];
        for (var i = 0; i < count; i++) {
          output.add(byte);
        }
      }
    }
    return Uint8List.fromList(output);
  }

  // -------------------------------------------------------------------------
  // 页面树
  // -------------------------------------------------------------------------

  static const _inheritableKeys = ['MediaBox', 'CropBox', 'Resources', 'Rotate'];

  static List<_Page> _collectPages(Map<int, Object?> objects) {
    _PdfDict? catalog;
    for (final value in objects.values) {
      if (value is _PdfDict && _isName(value.entries['Type'], 'Catalog')) {
        catalog = value;
        break;
      }
    }

    final pages = <_Page>[];
    if (catalog != null) {
      final root = catalog.entries['Pages'];
      if (root is _PdfRef) {
        _walkPageTree(root.number, objects, const {}, pages, <int>{});
      }
    }

    if (pages.isEmpty) {
      // 没有可用的 Catalog/Pages 时退化为按对象号收集页面。
      final numbers = objects.keys.toList()..sort();
      for (final number in numbers) {
        final value = objects[number];
        if (value is! _PdfDict || !_isName(value.entries['Type'], 'Page')) {
          continue;
        }
        final inherited = _inheritedFor(value, objects);
        pages.add(_Page(number, {...inherited, ...value.entries}));
      }
    }
    return pages;
  }

  static void _walkPageTree(
    int number,
    Map<int, Object?> objects,
    Map<String, Object?> inherited,
    List<_Page> output,
    Set<int> visited,
  ) {
    if (!visited.add(number)) return;
    final value = objects[number];
    if (value is! _PdfDict) return;

    final isTree = _isName(value.entries['Type'], 'Pages') ||
        value.entries['Kids'] is _PdfArray;
    if (!isTree) {
      final effective = <String, Object?>{...inherited};
      for (final entry in value.entries.entries) {
        effective[entry.key] = entry.value;
      }
      output.add(_Page(number, effective));
      return;
    }

    final kids = value.entries['Kids'];
    if (kids is! _PdfArray) return;
    final childInherited = <String, Object?>{...inherited};
    for (final key in _inheritableKeys) {
      final child = value.entries[key];
      if (child != null) childInherited[key] = child;
    }
    for (final kid in kids.items) {
      if (kid is _PdfRef) {
        _walkPageTree(kid.number, objects, childInherited, output, visited);
      }
    }
  }

  static Map<String, Object?> _inheritedFor(
    _PdfDict page,
    Map<int, Object?> objects,
  ) {
    final chain = <_PdfDict>[];
    var parent = page.entries['Parent'];
    var guard = 0;
    while (parent is _PdfRef && guard++ < 64) {
      final value = objects[parent.number];
      if (value is! _PdfDict) break;
      chain.add(value);
      parent = value.entries['Parent'];
    }
    final inherited = <String, Object?>{};
    for (final node in chain.reversed) {
      for (final key in _inheritableKeys) {
        final child = node.entries[key];
        if (child != null) inherited[key] = child;
      }
    }
    return inherited;
  }
}

// ---------------------------------------------------------------------------
// 对象解析器
// ---------------------------------------------------------------------------

class _Parser {
  _Parser(this.text, this.bytes);

  final String text;
  final Uint8List bytes;
  int pos = 0;

  /// 解析 `N G obj` 之后的对象体；若后面紧跟 stream 则一并读出原始字节。
  Object? parseIndirectObject() {
    final value = parseValue();
    skipWhitespace();
    if (value is _PdfDict && text.startsWith('stream', pos)) {
      final keywordEnd = pos + 6;
      if (keywordEnd < text.length &&
          _isRegular(text.codeUnitAt(keywordEnd))) {
        return value;
      }
      pos = keywordEnd;
      if (pos < text.length && text.codeUnitAt(pos) == 0x0D) pos++;
      if (pos < text.length && text.codeUnitAt(pos) == 0x0A) pos++;

      final dataStart = pos;
      Uint8List? data;
      final declared = _integerOf(value.entries['Length']);
      if (declared != null &&
          declared >= 0 &&
          dataStart + declared <= bytes.length) {
        var probe = dataStart + declared;
        while (probe < text.length &&
            _isWhitespace(text.codeUnitAt(probe))) {
          probe++;
        }
        if (text.startsWith('endstream', probe)) {
          data = Uint8List.sublistView(bytes, dataStart, dataStart + declared);
          pos = probe + 9;
        }
      }
      if (data == null) {
        final end = text.indexOf('endstream', dataStart);
        if (end < 0) throw const FormatException('stream 未结束');
        var dataEnd = end;
        if (dataEnd > dataStart && text.codeUnitAt(dataEnd - 1) == 0x0A) {
          dataEnd--;
        }
        if (dataEnd > dataStart && text.codeUnitAt(dataEnd - 1) == 0x0D) {
          dataEnd--;
        }
        data = Uint8List.sublistView(bytes, dataStart, dataEnd);
        pos = end + 9;
      }
      return _PdfStream(value, data);
    }
    return value;
  }

  void skipWhitespace() {
    while (pos < text.length) {
      final code = text.codeUnitAt(pos);
      if (_isWhitespace(code)) {
        pos++;
        continue;
      }
      if (code == 0x25) {
        pos++;
        while (pos < text.length) {
          final next = text.codeUnitAt(pos);
          if (next == 0x0A || next == 0x0D) break;
          pos++;
        }
        continue;
      }
      break;
    }
  }

  Object? parseValue() {
    skipWhitespace();
    if (pos >= text.length) {
      throw const FormatException('PDF 对象意外结束');
    }
    final code = text.codeUnitAt(pos);
    switch (code) {
      case 0x3C: // <
        if (pos + 1 < text.length && text.codeUnitAt(pos + 1) == 0x3C) {
          return _parseDictionary();
        }
        return _parseHexString();
      case 0x5B: // [
        return _parseArray();
      case 0x2F: // /
        return _parseName();
      case 0x28: // (
        return _parseLiteralString();
      case 0x2B:
      case 0x2D:
      case 0x2E:
        return _parseNumber();
      default:
        if (code >= 0x30 && code <= 0x39) return _parseNumber();
        if (code == 0x5D || code == 0x3E || code == 0x29) {
          throw const FormatException('PDF 字典/数组格式错误');
        }
        return _parseKeyword();
    }
  }

  Object? _parseKeyword() {
    final start = pos;
    while (pos < text.length && _isRegular(text.codeUnitAt(pos))) {
      pos++;
    }
    final token = text.substring(start, pos);
    switch (token) {
      case 'true':
        return true;
      case 'false':
        return false;
      case 'null':
        return null;
      default:
        throw FormatException('无法识别的 PDF 关键字: $token');
    }
  }

  Object? _parseNumber() {
    final start = pos;
    if (text.codeUnitAt(pos) == 0x2B || text.codeUnitAt(pos) == 0x2D) pos++;
    while (pos < text.length) {
      final code = text.codeUnitAt(pos);
      if ((code >= 0x30 && code <= 0x39) || code == 0x2E) {
        pos++;
        continue;
      }
      break;
    }
    final token = text.substring(start, pos);
    final value = num.tryParse(token);
    if (value == null) throw FormatException('无效数字: $token');

    // 尝试识别间接引用 `N G R`。
    if (value is int) {
      final resume = pos;
      skipWhitespace();
      final generationStart = pos;
      while (pos < text.length) {
        final code = text.codeUnitAt(pos);
        if (code >= 0x30 && code <= 0x39) {
          pos++;
        } else {
          break;
        }
      }
      if (pos > generationStart) {
        final generation =
            int.tryParse(text.substring(generationStart, pos));
        skipWhitespace();
        if (generation != null &&
            pos < text.length &&
            text.codeUnitAt(pos) == 0x52 /* R */) {
          final after = pos + 1;
          if (after >= text.length ||
              _isWhitespace(text.codeUnitAt(after)) ||
              _isDelimiter(text.codeUnitAt(after))) {
            pos = after;
            return _PdfRef(value, generation);
          }
        }
      }
      pos = resume;
    }
    return value;
  }

  _PdfName _parseName() {
    pos++; // '/'
    final buffer = StringBuffer();
    while (pos < text.length) {
      final code = text.codeUnitAt(pos);
      if (!_isRegular(code)) break;
      if (code == 0x23 && pos + 2 < text.length) {
        final value =
            int.tryParse(text.substring(pos + 1, pos + 3), radix: 16);
        if (value != null) {
          buffer.writeCharCode(value);
          pos += 3;
          continue;
        }
      }
      buffer.writeCharCode(code);
      pos++;
    }
    return _PdfName(buffer.toString());
  }

  _PdfString _parseHexString() {
    pos++; // '<'
    final digits = StringBuffer();
    while (pos < text.length) {
      final code = text.codeUnitAt(pos);
      if (code == 0x3E) {
        pos++;
        break;
      }
      if (!_isWhitespace(code)) digits.writeCharCode(code);
      pos++;
    }
    var hex = digits.toString();
    if (hex.length.isOdd) hex += '0';
    final result = Uint8List(hex.length ~/ 2);
    for (var index = 0; index < result.length; index++) {
      final value =
          int.tryParse(hex.substring(index * 2, index * 2 + 2), radix: 16);
      result[index] = value ?? 0;
    }
    return _PdfString(result);
  }

  _PdfString _parseLiteralString() {
    pos++; // '('
    final output = <int>[];
    var depth = 1;
    while (pos < text.length) {
      final code = text.codeUnitAt(pos);
      if (code == 0x5C) {
        pos++;
        if (pos >= text.length) break;
        final escape = text.codeUnitAt(pos);
        switch (escape) {
          case 0x6E:
            output.add(0x0A);
            pos++;
          case 0x72:
            output.add(0x0D);
            pos++;
          case 0x74:
            output.add(0x09);
            pos++;
          case 0x62:
            output.add(0x08);
            pos++;
          case 0x66:
            output.add(0x0C);
            pos++;
          case 0x28:
          case 0x29:
          case 0x5C:
            output.add(escape);
            pos++;
          case 0x0D:
            pos++;
            if (pos < text.length && text.codeUnitAt(pos) == 0x0A) pos++;
          case 0x0A:
            pos++;
          default:
            if (escape >= 0x30 && escape <= 0x37) {
              var octal = 0;
              var count = 0;
              while (count < 3 && pos < text.length) {
                final digit = text.codeUnitAt(pos);
                if (digit < 0x30 || digit > 0x37) break;
                octal = octal * 8 + (digit - 0x30);
                pos++;
                count++;
              }
              output.add(octal & 0xFF);
            } else {
              output.add(escape & 0xFF);
              pos++;
            }
        }
        continue;
      }
      if (code == 0x28) {
        depth++;
        output.add(code);
        pos++;
        continue;
      }
      if (code == 0x29) {
        depth--;
        pos++;
        if (depth == 0) break;
        output.add(code);
        continue;
      }
      output.add(code & 0xFF);
      pos++;
    }
    return _PdfString(Uint8List.fromList(output));
  }

  _PdfArray _parseArray() {
    pos++; // '['
    final items = <Object?>[];
    while (true) {
      skipWhitespace();
      if (pos >= text.length) break;
      if (text.codeUnitAt(pos) == 0x5D) {
        pos++;
        break;
      }
      items.add(parseValue());
    }
    return _PdfArray(items);
  }

  _PdfDict _parseDictionary() {
    pos += 2; // '<<'
    final entries = <String, Object?>{};
    while (true) {
      skipWhitespace();
      if (pos >= text.length) break;
      if (text.startsWith('>>', pos)) {
        pos += 2;
        break;
      }
      final key = parseValue();
      if (key is! _PdfName) {
        throw const FormatException('PDF 字典的键必须是名称');
      }
      entries[key.name] = parseValue();
    }
    return _PdfDict(entries);
  }
}

// ---------------------------------------------------------------------------
// 新 PDF 生成
// ---------------------------------------------------------------------------

class _PdfBuilder {
  _PdfBuilder() {
    catalogNumber = _reserve();
    pagesNumber = _reserve();
  }

  final Map<int, Object?> _objects = {};
  final Map<String, int> _copied = {};
  int _nextNumber = 1;

  late final int catalogNumber;
  late final int pagesNumber;

  int _reserve() => _nextNumber++;

  /// 复制一个页面及其引用闭包，返回新对象号。
  ///
  /// [sourceRect] 非空时把源页面指定区域等比居中映射到标准 A4 纵向页。
  int copyPage(
    _PdfDocument document,
    _Page page, {
    int rotateBy = 0,
    String variant = '',
    _PdfRect? sourceRect,
    double? targetWidth,
    double? targetHeight,
  }) {
    final key = '${document.id}:${page.number}:$variant';
    final existing = _copied[key];
    if (existing != null) return existing;

    final newNumber = _reserve();
    _copied[key] = newNumber;

    final dict = _PdfDict();
    for (final entry in page.effective.entries) {
      final name = entry.key;
      if (name == 'Parent' ||
          name == 'Annots' ||
          name == 'Outlines' ||
          name == 'B' ||
          name == 'Kids') {
        continue;
      }
      final rewritten = _rewriteValue(entry.value, document);
      if (!identical(rewritten, _dropValue)) {
        dict.entries[name] = rewritten;
      }
    }
    dict.entries['Type'] = const _PdfName('Page');
    dict.entries['Parent'] = _PdfRef(pagesNumber, 0);

    if (rotateBy != 0) {
      var base = 0;
      final origin = page.effective['Rotate'];
      if (origin is num) {
        base = origin.toInt();
      } else if (origin is _PdfRef) {
        final target = document.objects[origin.number];
        if (target is num) base = target.toInt();
      }
      var value = (base + rotateBy) % 360;
      if (value < 0) value += 360;
      if (value == 0) {
        dict.entries.remove('Rotate');
      } else {
        dict.entries['Rotate'] = value;
      }
    }

    if (sourceRect != null) {
      _fitToA4(dict, sourceRect, targetWidth, targetHeight);
    }

    _objects[newNumber] = dict;
    return newNumber;
  }

  static const double _a4Width = 595.2756;
  static const double _a4Height = 841.8898;

  /// 把源矩形等比居中映射到目标页面：原始内容放进 Form XObject，
  /// 由 BBox 完成裁剪，再用 Matrix 缩放平移后绘制。
  ///
  /// 不用外层 `q … Q` 包裹，因为不少试卷的内容流 q/Q 并不配对，
  /// 在外层进行图形状态操作会被提前弹栈导致裁剪失效。
  /// 不栅格化页面，文字、矢量图与图片质量保持不变。
  void _fitToA4(
    _PdfDict dict,
    _PdfRect source,
    double? targetWidth,
    double? targetHeight,
  ) {
    final width = targetWidth ?? _a4Width;
    final height = targetHeight ?? _a4Height;
    final scale = math.min(width / source.width, height / source.height);
    final tx = (width - source.width * scale) / 2 - source.left * scale;
    final ty = (height - source.height * scale) / 2 - source.bottom * scale;

    final content = _mergeContent(dict.entries.remove('Contents'));
    final resources = dict.entries.remove('Resources');
    final formNumber = _reserve();
    _objects[formNumber] = _PdfStream(
      _PdfDict({
        'Type': const _PdfName('XObject'),
        'Subtype': const _PdfName('Form'),
        // BBox 在表单空间（即源页面坐标）中描述裁剪区域。
        'BBox': _PdfArray([
          source.left,
          source.bottom,
          source.right,
          source.top,
        ]),
        'Matrix': _PdfArray([scale, 0, 0, scale, tx, ty]),
        if (resources is _PdfDict) 'Resources': resources,
        'Length': content.length,
      }),
      content,
    );

    dict.entries['Resources'] = _PdfDict({
      'XObject': _PdfDict({'Fm0': _PdfRef(formNumber, 0)}),
    });
    dict.entries['Contents'] = _PdfArray([
      _PdfRef(_addRawStream(latin1.encode('q /Fm0 Do Q\n')), 0),
    ]);

    dict.entries['MediaBox'] = _PdfArray([0, 0, width, height]);
    dict.entries['CropBox'] = _PdfArray([0, 0, width, height]);
    dict.entries.remove('TrimBox');
    dict.entries.remove('BleedBox');
    dict.entries.remove('ArtBox');
  }

  /// 解码并合并页面的多个内容流；无法解码时保留原始字节。
  Uint8List _mergeContent(Object? contents) {
    final numbers = <int>[];
    if (contents is _PdfRef) {
      numbers.add(contents.number);
    } else if (contents is _PdfArray) {
      for (final item in contents.items) {
        if (item is _PdfRef) numbers.add(item.number);
      }
    }
    final builder = BytesBuilder(copy: false);
    for (final number in numbers) {
      final value = _objects[number];
      if (value is! _PdfStream) continue;
      final decoded =
          _PdfDocument._decodeStream(value.dict, value.data) ?? value.data;
      builder.add(decoded);
      builder.addByte(0x0A);
    }
    return builder.takeBytes();
  }

  int _addRawStream(Uint8List data) {
    final number = _reserve();
    _objects[number] = _PdfStream(_PdfDict({'Length': data.length}), data);
    return number;
  }

  int _copyObject(_PdfDocument document, int number) {
    final key = '${document.id}:$number';
    final existing = _copied[key];
    if (existing != null) return existing;

    final newNumber = _reserve();
    _copied[key] = newNumber;

    final value = document.objects[number];
    if (value == null) {
      _objects[newNumber] = null;
      return newNumber;
    }
    if (value is _PdfStream) {
      final dict = _rewriteDict(
        value.dict,
        document,
        skip: const {'Length', 'Parent', 'Annots', 'Outlines'},
      );
      dict.entries['Length'] = value.data.length;
      _objects[newNumber] = _PdfStream(dict, value.data);
    } else if (value is _PdfDict) {
      _objects[newNumber] = _rewriteDict(
        value,
        document,
        skip: const {'Parent', 'Annots', 'Outlines', 'B'},
      );
    } else {
      _objects[newNumber] = _rewriteValue(value, document);
    }
    return newNumber;
  }

  Object? _rewriteValue(Object? value, _PdfDocument document) {
    if (value is _PdfRef) {
      if (value.number <= 0 || !document.objects.containsKey(value.number)) {
        return _dropValue;
      }
      return _PdfRef(_copyObject(document, value.number), 0);
    }
    if (value is _PdfArray) {
      final items = <Object?>[];
      for (final item in value.items) {
        final rewritten = _rewriteValue(item, document);
        items.add(identical(rewritten, _dropValue) ? null : rewritten);
      }
      return _PdfArray(items);
    }
    if (value is _PdfDict) {
      return _rewriteDict(value, document);
    }
    if (value is _PdfStream) {
      // 流只能作为间接对象存在；嵌入在容器里的流按不支持处理。
      return _dropValue;
    }
    return value;
  }

  _PdfDict _rewriteDict(
    _PdfDict source,
    _PdfDocument document, {
    Set<String> skip = const {},
  }) {
    final result = _PdfDict();
    for (final entry in source.entries.entries) {
      if (skip.contains(entry.key)) continue;
      final rewritten = _rewriteValue(entry.value, document);
      if (identical(rewritten, _dropValue)) continue;
      result.entries[entry.key] = rewritten;
    }
    return result;
  }

  Uint8List finish(List<_PdfRef> pageReferences) {
    _objects[catalogNumber] = _PdfDict({
      'Type': const _PdfName('Catalog'),
      'Pages': _PdfRef(pagesNumber, 0),
    });
    _objects[pagesNumber] = _PdfDict({
      'Type': const _PdfName('Pages'),
      'Kids': _PdfArray(List<Object?>.from(pageReferences)),
      'Count': pageReferences.length,
    });
    return _serializeDocument();
  }

  Uint8List _serializeDocument() {
    final output = BytesBuilder(copy: false);
    output.add(latin1.encode('%PDF-1.7\n'));
    output.add(Uint8List.fromList(const [0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A]));

    final offsets = <int, int>{};
    for (var number = 1; number < _nextNumber; number++) {
      offsets[number] = output.length;
      _writeObject(output, number, _objects[number]);
    }

    final xrefOffset = output.length;
    output.add(latin1.encode('xref\n0 $_nextNumber\n'));
    output.add(latin1.encode('0000000000 65535 f \n'));
    for (var number = 1; number < _nextNumber; number++) {
      final offset = offsets[number] ?? 0;
      output.add(
        latin1.encode('${offset.toString().padLeft(10, '0')} 00000 n \n'),
      );
    }
    output.add(latin1.encode(
      'trailer\n<< /Size $_nextNumber /Root $catalogNumber 0 R >>\n'
      'startxref\n$xrefOffset\n%%EOF\n',
    ));
    return output.takeBytes();
  }

  static void _writeObject(BytesBuilder output, int number, Object? value) {
    output.add(latin1.encode('$number 0 obj\n'));
    if (value is _PdfStream) {
      output.add(latin1.encode('${_serialize(value.dict)}\nstream\n'));
      output.add(value.data);
      output.add(latin1.encode('\nendstream\n'));
    } else {
      output.add(latin1.encode('${_serialize(value)}\n'));
    }
    output.add(latin1.encode('endobj\n'));
  }

  static String _serialize(Object? value) {
    if (value == null) return 'null';
    if (value is bool) return value ? 'true' : 'false';
    if (value is int) return value.toString();
    if (value is double) return _formatNumber(value);
    if (value is _PdfName) return '/${_escapeName(value.name)}';
    if (value is _PdfString) return _hexString(value.bytes);
    if (value is _PdfRef) return '${value.number} ${value.generation} R';
    if (value is _PdfArray) {
      return '[${value.items.map(_serialize).join(' ')}]';
    }
    if (value is _PdfDict) {
      final buffer = StringBuffer('<<');
      value.entries.forEach((key, child) {
        buffer.write(' /${_escapeName(key)} ${_serialize(child)}');
      });
      buffer.write(' >>');
      return buffer.toString();
    }
    throw PdfToolException('无法写入不支持的 PDF 对象');
  }

  static String _escapeName(String name) {
    final buffer = StringBuffer();
    for (final code in name.codeUnits) {
      if (code >= 0x21 &&
          code <= 0x7E &&
          code != 0x23 &&
          !_isDelimiter(code)) {
        buffer.writeCharCode(code);
      } else {
        buffer.write('#');
        buffer.write(code.toRadixString(16).padLeft(2, '0').toUpperCase());
      }
    }
    return buffer.toString();
  }

  static String _hexString(Uint8List bytes) {
    final buffer = StringBuffer('<');
    for (final byte in bytes) {
      buffer.write(byte.toRadixString(16).padLeft(2, '0').toUpperCase());
    }
    buffer.write('>');
    return buffer.toString();
  }

  static String _formatNumber(double value) {
    if (value.isNaN || value.isInfinite) return '0';
    if (value == value.roundToDouble() && value.abs() < 1e15) {
      return value.toInt().toString();
    }
    var text = value.toString();
    if (text.contains('e') || text.contains('E')) {
      text = value.toStringAsFixed(6);
    }
    if (text.contains('.')) {
      text = text.replaceFirst(RegExp(r'0+$'), '');
      if (text.endsWith('.')) text = text.substring(0, text.length - 1);
    }
    return text.isEmpty ? '0' : text;
  }
}

// ---------------------------------------------------------------------------
// 通用工具
// ---------------------------------------------------------------------------

bool _isName(Object? value, String name) =>
    value is _PdfName && value.name == name;

int? _integerOf(Object? value) {
  if (value is int) return value;
  if (value is double && value == value.roundToDouble()) return value.toInt();
  return null;
}

bool _isHexDigit(int code) =>
    (code >= 0x30 && code <= 0x39) ||
    (code >= 0x41 && code <= 0x46) ||
    (code >= 0x61 && code <= 0x66);

bool _isWhitespace(int code) =>
    code == 0x00 ||
    code == 0x09 ||
    code == 0x0A ||
    code == 0x0C ||
    code == 0x0D ||
    code == 0x20;

bool _isDelimiter(int code) =>
    code == 0x28 || // (
    code == 0x29 || // )
    code == 0x3C || // <
    code == 0x3E || // >
    code == 0x5B || // [
    code == 0x5D || // ]
    code == 0x7B || // {
    code == 0x7D || // }
    code == 0x2F || // /
    code == 0x25; // %

bool _isRegular(int code) => !_isWhitespace(code) && !_isDelimiter(code);
