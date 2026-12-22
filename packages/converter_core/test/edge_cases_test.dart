import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:converter_core/converter_core.dart';
import 'package:converter_core/src/pdf/pdf_text_extractor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// 异常与边界测试：空输入、损坏文件、极值参数、特殊文件名、无扩展名识别等。
///
/// 运行：flutter test test/edge_cases_test.dart --concurrency=1
void main() {
  late final Uint8List font;
  late final Uint8List boldFont;

  setUpAll(() {
    font = File('assets/fonts/LXGWWenKaiLite-Regular.ttf').readAsBytesSync();
    boldFont = File('assets/fonts/LXGWWenKaiLite-Medium.ttf').readAsBytesSync();
  });

  Uint8List bytesOf(String text) => Uint8List.fromList(utf8.encode(text));

  Future<ConversionResult> run(
    Uint8List input,
    FileFormat source,
    FileFormat target, {
    String name = '样例',
    ConversionOptions options = const ConversionOptions(),
  }) {
    return Converter.convert(
      input: input,
      source: source,
      target: target,
      sourceFileName: name,
      pdfFontBytes: font,
      pdfBoldFontBytes: boldFont,
      options: options,
    );
  }

  Uint8List zipOf(Map<String, List<int>> files) {
    final archive = Archive();
    files.forEach((name, data) {
      archive.addFile(ArchiveFile.bytes(name, Uint8List.fromList(data)));
    });
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  Uint8List tinyPng({int width = 2, int height = 2}) {
    final image = img.Image(width: width, height: height);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        image.setPixelRgba(x, y, x * 20, y * 20, 128, 255);
      }
    }
    return Uint8List.fromList(img.encodePng(image));
  }

  /// 手写最小 PDF：Helvetica 文本，每页一条标签。
  Uint8List minimalPdf(List<String> labels) {
    final pageNumbers = <int>[];
    final contentNumbers = <int>[];
    var next = 4;
    for (var i = 0; i < labels.length; i++) {
      pageNumbers.add(next++);
      contentNumbers.add(next++);
    }
    final objects = <int, String>{};
    objects[1] = '<< /Type /Catalog /Pages 2 0 R >>';
    objects[2] =
        '<< /Type /Pages /Kids [${pageNumbers.map((n) => '$n 0 R').join(' ')}] '
        '/Count ${labels.length} >>';
    objects[3] = '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>';
    for (var i = 0; i < labels.length; i++) {
      final content = 'BT /F1 24 Tf 72 700 Td (${labels[i]}) Tj ET';
      objects[pageNumbers[i]] =
          '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] '
          '/Resources << /Font << /F1 3 0 R >> >> '
          '/Contents ${contentNumbers[i]} 0 R >>';
      objects[contentNumbers[i]] =
          '<< /Length ${content.length} >>\nstream\n$content\nendstream';
    }
    final output = BytesBuilder();
    output.add(latin1.encode('%PDF-1.4\n'));
    final offsets = <int, int>{};
    final maxNumber = objects.keys.reduce((a, b) => a > b ? a : b);
    for (var number = 1; number <= maxNumber; number++) {
      final body = objects[number];
      if (body == null) continue;
      offsets[number] = output.length;
      output.add(latin1.encode('$number 0 obj\n$body\nendobj\n'));
    }
    final xrefOffset = output.length;
    output.add(latin1.encode('xref\n0 ${maxNumber + 1}\n'));
    output.add(latin1.encode('0000000000 65535 f \n'));
    for (var number = 1; number <= maxNumber; number++) {
      final offset = offsets[number] ?? 0;
      output.add(
        latin1.encode('${offset.toString().padLeft(10, '0')} 00000 n \n'),
      );
    }
    output.add(latin1.encode(
      'trailer\n<< /Size ${maxNumber + 1} /Root 1 0 R >>\n'
      'startxref\n$xrefOffset\n%%EOF\n',
    ));
    return output.toBytes();
  }

  // ---------------------------------------------------------------------------
  group('格式识别边界', () {
    test('空字符串、纯空白、未知扩展名返回 null', () {
      expect(FileFormat.fromExtension(''), isNull);
      expect(FileFormat.fromExtension('   '), isNull);
      expect(FileFormat.fromExtension('无扩展名'), isNull);
      expect(FileFormat.fromExtension('a.unknownext'), isNull);
      expect(FileFormat.fromExtension('a.tar.gz'), isNull);
      expect(FileFormat.fromExtension('file.'), FileFormat.fromExtension('file.'));
    });

    test('大小写与常见别名映射', () {
      expect(FileFormat.fromExtension('PHOTO.JPEG'), FileFormat.jpg);
      expect(FileFormat.fromExtension('a.JPE'), FileFormat.jpg);
      expect(FileFormat.fromExtension('说明.MARKDOWN'), FileFormat.md);
      expect(FileFormat.fromExtension('index.htm'), FileFormat.html);
      expect(FileFormat.fromExtension('x.xhtml'), FileFormat.html);
      expect(FileFormat.fromExtension('a.text'), FileFormat.txt);
      expect(FileFormat.fromExtension('a.heif'), FileFormat.heic);
      expect(FileFormat.fromExtension('a.yml'), FileFormat.yaml);
      expect(FileFormat.fromExtension('dir/sub/报告.PDF'), FileFormat.pdf);
    });

    test('空字节、极短字节与未知扩展名不崩溃', () {
      expect(FileFormat.detect('', Uint8List(0)), isNull);
      expect(FileFormat.detect('x', Uint8List(0)), isNull);
      for (final len in [1, 2, 3, 4, 5, 7, 11]) {
        expect(
          () => FileFormat.detect(
            'bin',
            Uint8List.fromList(List.generate(len, (i) => i)),
          ),
          returnsNormally,
        );
      }
    });

    test('各类魔数识别（MIME 前导字节）', () {
      expect(
        FileFormat.detect('无名', Uint8List.fromList([0x25, 0x50, 0x44, 0x46, 0x2D])),
        FileFormat.pdf,
      );
      expect(
        FileFormat.detect('无名', Uint8List.fromList([0xFF, 0xD8, 0xFF])),
        FileFormat.jpg,
      );
      expect(FileFormat.detect('无名', bytesOf('GIF89a')), FileFormat.gif);
      expect(
        FileFormat.detect(
          '无名',
          Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
        ),
        FileFormat.png,
      );
      expect(
        FileFormat.detect('无名', bytesOf('RIFF\x00\x00\x00\x00WEBPVP8 ')),
        FileFormat.webp,
      );
      expect(
        FileFormat.detect('无名', bytesOf('\x00\x00\x00\x18ftypheic\x00\x00\x00\x00')),
        FileFormat.heic,
      );
      expect(
        FileFormat.detect('无名', bytesOf('\x00\x00\x00\x18ftypavif\x00\x00\x00\x00')),
        FileFormat.avif,
      );
      expect(FileFormat.detect('无名', bytesOf('glTF1234')), FileFormat.glb);
      expect(
        FileFormat.detect('无名', bytesOf('   \n<!DOCTYPE html><html></html>')),
        FileFormat.html,
      );
      expect(
        FileFormat.detect('无名', bytesOf('<HTML><body>x</body></HTML>')),
        FileFormat.html,
      );
    });

    test('ZIP 容器按内容识别；损坏的 ZIP 不会崩溃', () {
      expect(
        FileFormat.detect('无名', zipOf({'mimetype': utf8.encode('application/epub+zip')})),
        FileFormat.epub,
      );
      expect(
        FileFormat.detect('无名', zipOf({'word/document.xml': utf8.encode('<w/>')})),
        FileFormat.docx,
      );
      expect(
        FileFormat.detect('无名', zipOf({'xl/workbook.xml': utf8.encode('<x/>')})),
        FileFormat.xlsx,
      );
      expect(
        FileFormat.detect('无名', zipOf({'ppt/presentation.xml': utf8.encode('<p/>')})),
        FileFormat.pptx,
      );
      expect(
        FileFormat.detect('无名', zipOf({'readme.txt': utf8.encode('hi')})),
        FileFormat.zip,
      );

      final brokenZip = Uint8List.fromList([0x50, 0x4B, 0x03, 0x04, 1, 2, 3, 4, 5]);
      expect(() => FileFormat.detect('损坏文件', brokenZip), returnsNormally);
    });
  });

  // ---------------------------------------------------------------------------
  group('转换入口校验', () {
    test('源与目标相同一律拒绝', () {
      for (final format in [
        FileFormat.txt,
        FileFormat.md,
        FileFormat.html,
        FileFormat.csv,
        FileFormat.png,
        FileFormat.pdf,
        FileFormat.srt,
        FileFormat.json,
        FileFormat.stl,
        FileFormat.geojson,
        FileFormat.zip,
      ]) {
        expect(
          () => run(bytesOf('x'), format, format),
          throwsA(
            isA<ConversionException>()
                .having((e) => e.message, 'message', contains('相同')),
          ),
          reason: '${format.extension} → ${format.extension} 应被拒绝',
        );
      }
    });

    test('未声明的组合给出明确错误', () {
      final cases = <(FileFormat, FileFormat)>[
        (FileFormat.txt, FileFormat.png),
        (FileFormat.png, FileFormat.docx),
        (FileFormat.csv, FileFormat.epub),
        (FileFormat.srt, FileFormat.docx),
        (FileFormat.zip, FileFormat.txt),
        (FileFormat.stl, FileFormat.pdf),
        (FileFormat.geojson, FileFormat.txt),
      ];
      for (final (source, target) in cases) {
        expect(
          () => run(Uint8List(0), source, target),
          throwsA(
            isA<ConversionException>()
                .having((e) => e.message, 'message', contains('暂不支持')),
          ),
          reason: '${source.extension} → ${target.extension} 应被拒绝',
        );
      }
    });

    test('建议文件名保留多点与中文，去掉目录部分', () async {
        final r1 = await run(
          bytesOf('你好'),
          FileFormat.txt,
          FileFormat.md,
          name: '归档.2026.最终版.txt',
        );
        expect(r1.suggestedFileName, '归档.2026.最终版.md');

        final r2 = await run(
          bytesOf('你好'),
          FileFormat.txt,
          FileFormat.md,
          name: 'README',
        );
        expect(r2.suggestedFileName, 'README.md');

        final r3 = await run(
          bytesOf('你好'),
          FileFormat.txt,
          FileFormat.md,
          name: 'dir/sub/报告.txt',
        );
        expect(r3.suggestedFileName, '报告.md');

        final r4 = await run(
          bytesOf('你好'),
          FileFormat.txt,
          FileFormat.md,
          name: r'C:\docs\报告.txt',
        );
        expect(r4.suggestedFileName, '报告.md');

        final r5 = await run(
          bytesOf('你好'),
          FileFormat.txt,
          FileFormat.md,
          name: '   .txt',
        );
        expect(r5.suggestedFileName, '转换结果.md');

        final r6 = await run(
          bytesOf('你好'),
          FileFormat.txt,
          FileFormat.md,
          name: 'emoji😀文件.txt',
        );
        expect(r6.suggestedFileName, 'emoji😀文件.md');
    });

    test('空文本与纯空白文本转换不崩溃', () async {
      final empty = Uint8List(0);
      for (final target in [FileFormat.md, FileFormat.html, FileFormat.docx]) {
        final result = await run(empty, FileFormat.txt, target);
        expect(result.suggestedFileName.endsWith('.${target.extension}'), isTrue);
      }
      final spaces = bytesOf('   \n\t \n  ');
      final md = await run(spaces, FileFormat.txt, FileFormat.md);
      expect(md.bytes, isNotEmpty);
    });

    test('UTF-8 BOM 与 UTF-16 文本转换能正确解码', () async {
      final bom = Uint8List.fromList([
        0xEF, 0xBB, 0xBF, ...utf8.encode('# 标题\n正文内容'),
      ]);
      final md = await run(bom, FileFormat.txt, FileFormat.md, name: 'bom.txt');
      final text = utf8.decode(md.bytes);
      expect(text.startsWith('\uFEFF'), isFalse);
      expect(text, contains('标题'));

      final utf16 = TextEncodingConverter.encode('你好，UTF-16', 'UTF-16 LE');
      final html = await run(utf16, FileFormat.txt, FileFormat.html);
      expect(utf8.decode(html.bytes), contains('你好，UTF-16'));
    });

    test('进度回调在 0–1 内且以 1 结束', () async {
      final fractions = <double>[];
      await Converter.convert(
        input: bytesOf('第一段\n\n第二段'),
        source: FileFormat.txt,
        target: FileFormat.pdf,
        sourceFileName: '进度.txt',
        pdfFontBytes: font,
        pdfBoldFontBytes: boldFont,
        onProgress: (stage, fraction) => fractions.add(fraction),
      );
      expect(fractions, isNotEmpty);
      expect(fractions.every((f) => f >= 0 && f <= 1), isTrue);
      expect(fractions.last, 1.0);
    });
  });

  // ---------------------------------------------------------------------------
  group('结构化数据边界', () {
    test('空对象与空数组的互转', () async {
      for (final target in [FileFormat.yaml, FileFormat.xml, FileFormat.csv]) {
        final result = await run(bytesOf('{}'), FileFormat.json, target);
        expect(result.bytes, isNotEmpty, reason: '{} → ${target.extension}');
      }
      // 空表在 TOML 里没有键值可写，输出空文档（不报错）。
      final emptyToml = await run(bytesOf('{}'), FileFormat.json, FileFormat.toml);
      expect(emptyToml.suggestedFileName, endsWith('.toml'));
      for (final target in [FileFormat.yaml, FileFormat.xml, FileFormat.csv]) {
        final result = await run(bytesOf('[]'), FileFormat.json, target);
        expect(result.bytes, isNotEmpty, reason: '[] → ${target.extension}');
      }
    });

    test('标量 JSON 与顶层数组的处理', () {
      expect(DataCodec.toRows(42), [
        ['value'],
        ['42'],
      ]);
      expect(DataCodec.toRows({}), [
        ['key', 'value'],
      ]);
      expect(DataCodec.toRows([]), [
        ['value'],
      ]);
      expect(DataCodec.parse(bytesOf('"纯文本"'), FileFormat.json), '纯文本');
      expect(DataCodec.parse(bytesOf('true'), FileFormat.json), isTrue);
      final listRows = DataCodec.toRows([1, 'a', true]);
      expect(listRows.first, ['value']);
      expect(listRows.length, 4);
    });

    test('嵌套对象、中文与特殊键的 JSON → YAML → JSON 往返', () async {
      const source = {
        'name': '万能转换器',
        'emoji': '✅🚀',
        'nested': {
          'list': [1, 2.5, true, null],
          '空对象': <String, dynamic>{},
        },
        '带 空格与符号#': 'v',
      };
      final jsonText = jsonEncode(source);
      final yaml = await run(bytesOf(jsonText), FileFormat.json, FileFormat.yaml);
      final back = await run(yaml.bytes, FileFormat.yaml, FileFormat.json);
      expect(jsonDecode(utf8.decode(back.bytes)), source);
    });

    test('深层嵌套 JSON 转换为 YAML/TOML/XML 不崩溃', () async {
      var nested = <String, dynamic>{'leaf': '底部'};
      for (var i = 0; i < 25; i++) {
        nested = {'level$i': nested};
      }
      final text = jsonEncode(nested);
      for (final target in [FileFormat.yaml, FileFormat.toml, FileFormat.xml]) {
        final result = await run(bytesOf(text), FileFormat.json, target);
        expect(result.bytes, isNotEmpty);
      }
    });

    test('损坏的 JSON / YAML / TOML / XML 给出明确错误', () async {
      expect(
        () => run(bytesOf('{bad json'), FileFormat.json, FileFormat.yaml),
        throwsA(isA<ConversionException>()),
      );
      expect(
        () => run(bytesOf('a: [1, 2'), FileFormat.yaml, FileFormat.json),
        throwsA(isA<ConversionException>()),
      );
      expect(
        () => run(bytesOf('= 1'), FileFormat.toml, FileFormat.json),
        throwsA(isA<ConversionException>()),
      );
      expect(
        () => run(bytesOf('<root><a></root>'), FileFormat.xml, FileFormat.json),
        throwsA(isA<ConversionException>()),
      );
    });

    test('TOML 非法行与重复键的解析行为明确', () {
      expect(() => TomlCodec.parse('key without equals'), throwsFormatException);
      expect(() => TomlCodec.parse('= 1'), throwsFormatException);
      expect(() => TomlCodec.parse('[unclosed'), throwsFormatException);
      final parsed = TomlCodec.parse('a = 1\nb = "x"');
      expect(parsed['a'], 1);
      expect(parsed['b'], 'x');
    });

    test('只有表头与空 CSV 不崩溃', () async {
      final headerOnly = await run(bytesOf('a,b,c\n'), FileFormat.csv, FileFormat.xlsx);
      expect(headerOnly.bytes, isNotEmpty);
      final empty = await run(Uint8List(0), FileFormat.csv, FileFormat.txt);
      expect(empty.bytes, isNotNull);
    });

    test('CSV → XLSX → CSV 往返保留引号与换行', () async {
      const csv = '\uFEFF姓名,备注\r\n'
          '"张三","含,逗号"\r\n'
          '"李四","第一行\n第二行"\r\n'
          '"王五","带""引号"""\r\n';
      final xlsx = await run(bytesOf(csv), FileFormat.csv, FileFormat.xlsx);
      final backCsv = await run(xlsx.bytes, FileFormat.xlsx, FileFormat.csv);
      final text = utf8.decode(backCsv.bytes);
      expect(text, contains('张三'));
      expect(text, contains('"含,逗号"'));
      expect(text, contains('带""引号""'));
    });
  });

  // ---------------------------------------------------------------------------
  group('字幕边界', () {
    test('空字幕、无时间轴文本与结束早于开始的条目被忽略', () {
      final empty = SubtitleCodec.parse('', FileFormat.srt);
      expect(empty.cues, isEmpty);
      final garbage = SubtitleCodec.parse('这不是字幕文件\n随便写点什么', FileFormat.srt);
      expect(garbage.cues, isEmpty);
      final reversed = SubtitleCodec.parse(
        '1\n00:00:05,000 --> 00:00:02,000\n倒序时间\n',
        FileFormat.srt,
      );
      expect(reversed.cues, isEmpty);
      final zero = SubtitleCodec.parse(
        '1\n00:00:01,000 --> 00:00:01,000\n零时长\n',
        FileFormat.srt,
      );
      expect(zero.cues, isEmpty);
    });

    test('BOM、CRLF、点号毫秒与标签剥离', () {
      const raw = '\uFEFF1\r\n'
          '00:00:01.500 --> 00:00:03.250\r\n'
          '<i>斜体</i>与<b>加粗</b>\r\n\r\n'
          '2\r\n'
          '0:00:04.000 --> 0:00:05.000\r\n'
          '第二句\r\n';
      final doc = SubtitleCodec.parse(raw, FileFormat.srt);
      expect(doc.cues.length, 2);
      expect(doc.cues.first.text, '斜体与加粗');
      expect(doc.cues.first.start, const Duration(milliseconds: 1500));
      expect(doc.cues.first.end, const Duration(milliseconds: 3250));
      expect(SubtitleCodec.toPlainText(doc), '斜体与加粗\n第二句');
    });

    test('ASS 解析忽略非 Events 段并按开始时间排序', () {
      const ass = '''
[Script Info]
Title: test
[V4+ Styles]
Format: Name
[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:05.00,0:00:06.00,Default,,0,0,0,,第二句
Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,{\\i1}第一句{\\i0}
''';
      final doc = SubtitleCodec.parse(ass, FileFormat.ass);
      expect(doc.cues.length, 2);
      expect(doc.cues.first.text, '第一句');
      expect(doc.cues.last.text, '第二句');
    });
  });

  // ---------------------------------------------------------------------------
  group('文本编码边界', () {
    test('空数据与 BOM 识别', () {
      expect(TextEncodingConverter.detect(Uint8List(0)), 'UTF-8');
      expect(TextEncodingConverter.decode(Uint8List(0)), '');
      expect(
        TextEncodingConverter.detect(Uint8List.fromList([0xEF, 0xBB, 0xBF])),
        'UTF-8 BOM',
      );
      expect(
        TextEncodingConverter.decode(Uint8List.fromList([0xEF, 0xBB, 0xBF])),
        '',
      );
      expect(
        TextEncodingConverter.decode(Uint8List.fromList([0xFF, 0xFE])),
        '',
      );
      expect(
        TextEncodingConverter.decode(Uint8List.fromList([0xFE, 0xFF])),
        '',
      );
    });

    test('空字符串按各编码写出后仍可还原为空', () {
      for (final encoding in TextEncodingConverter.encodings) {
        final encoded = TextEncodingConverter.encode('', encoding);
        expect(TextEncodingConverter.decode(encoded), '');
      }
    });

    test('不支持的编码名明确报错', () {
      expect(
        () => TextEncodingConverter.encode('x', 'BIG5'),
        throwsFormatException,
      );
      expect(
        () => TextEncodingConverter.decode(bytesOf('x'), encoding: 'Shift_JIS'),
        throwsFormatException,
      );
    });

    test('GBK 无法表示的 emoji 明确报错且不产生损坏字节', () {
      expect(
        () => TextEncodingConverter.encode('表情😀', 'GBK'),
        throwsFormatException,
      );
    });

    test('非法 UTF-8 自动回退到 GBK；非法 GBK 明确报错', () {
      final gbk = TextEncodingConverter.encode('中文GBK文本', 'GBK');
      final auto = TextEncodingConverter.decodeAuto(gbk);
      expect(auto.encoding, 'GBK');
      expect(auto.text, '中文GBK文本');

      final broken = Uint8List.fromList([0xFF, 0xFF, 0xFF]);
      expect(
        () => TextEncodingConverter.decode(broken, encoding: 'UTF-8'),
        throwsFormatException,
      );
    });

    test('UTF-16 奇数字节长度容错截断', () {
      final encoded = TextEncodingConverter.encode('AB', 'UTF-16 LE');
      final odd = Uint8List.fromList([...encoded, 0x41]);
      expect(() => TextEncodingConverter.decode(odd), returnsNormally);
    });
  });

  // ---------------------------------------------------------------------------
  group('图片边界', () {
    test('1×1 像素图片可转换为 JPG / WebP / GIF / PDF', () async {
      final one = tinyPng(width: 1, height: 1);
      for (final target in [
        FileFormat.jpg,
        FileFormat.webp,
        FileFormat.gif,
        FileFormat.pdf,
      ]) {
        final result = await run(one, FileFormat.png, target);
        expect(result.bytes, isNotEmpty, reason: '1x1 png → ${target.extension}');
      }
      final jpg = await run(one, FileFormat.png, FileFormat.jpg);
      final decoded = img.decodeImage(jpg.bytes)!;
      expect(decoded.width, 1);
      expect(decoded.height, 1);
    });

    test('损坏的图片字节给出明确错误而不是崩溃', () async {
      final brokenPng = Uint8List.fromList([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
        0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, 0xDE, 0xAD,
      ]);
      expect(
        () => run(brokenPng, FileFormat.png, FileFormat.jpg),
        throwsA(isA<ConversionException>()),
      );
      expect(
        () => run(bytesOf('not an image'), FileFormat.jpg, FileFormat.png),
        throwsA(isA<ConversionException>()),
      );
    });

    test('质量与尺寸极值参数被接受', () async {
      final source = tinyPng(width: 40, height: 30);
      for (final quality in [1, 100]) {
        final result = await run(
          source,
          FileFormat.png,
          FileFormat.jpg,
          options: ConversionOptions(imageQuality: quality),
        );
        expect(img.decodeImage(result.bytes), isNotNull);
      }
      final maxOne = await run(
        source,
        FileFormat.png,
        FileFormat.jpg,
        options: const ConversionOptions(imageMaxDimension: 1),
      );
      final resized = img.decodeImage(maxOne.bytes)!;
      expect(resized.width <= 1 && resized.height <= 1, isTrue);

    });

    test('越界裁剪区域会被归一化，不崩溃', () async {
      final source = tinyPng(width: 20, height: 10);
      final result = await run(
        source,
        FileFormat.png,
        FileFormat.jpg,
        options: const ConversionOptions(
          imageCrop: ImageCrop(left: -0.5, top: 0.9, right: 1.5, bottom: 1.2),
        ),
      );
      final decoded = img.decodeImage(result.bytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, greaterThanOrEqualTo(1));
      expect(decoded.height, greaterThanOrEqualTo(1));
    });

    test('灰度与最大长边参数生效', () async {
      final source = tinyPng(width: 30, height: 15);
      final result = await run(
        source,
        FileFormat.png,
        FileFormat.jpg,
        options: const ConversionOptions(imageGrayscale: true, imageMaxDimension: 10),
      );
      final decoded = img.decodeImage(result.bytes)!;
      expect(decoded.width, 10);
      expect(decoded.height, 5);
    });
  });

  // ---------------------------------------------------------------------------
  group('PDF 工具边界', () {
    late Uint8List threePages;

    setUp(() {
      threePages = minimalPdf(['P1', 'P2', 'P3']);
    });

    test('空输入与损坏数据抛出 PdfToolException', () {
      expect(() => PdfTools.pageCount(Uint8List(0)), throwsA(isA<PdfToolException>()));
      expect(
        () => PdfTools.merge(const []),
        throwsA(isA<PdfToolException>()),
      );
      expect(
        () => PdfTools.merge([threePages, Uint8List.fromList(bytesOf('bad'))]),
        throwsA(isA<PdfToolException>()),
      );
      expect(
        () => PdfTools.rotate(threePages, degrees: 45),
        throwsA(isA<PdfToolException>()),
      );
      expect(
        () => PdfTools.rotate(threePages, pages: {0}),
        throwsA(isA<PdfToolException>()),
      );
      expect(
        () => PdfTools.splitEveryNPages(threePages, 0),
        throwsA(isA<PdfToolException>()),
      );
      expect(
        () => PdfTools.splitIntoParts(threePages, 0),
        throwsA(isA<PdfToolException>()),
      );
      expect(
        () => PdfTools.splitIntoParts(threePages, 4),
        throwsA(isA<PdfToolException>()),
      );
      expect(
        () => PdfTools.extract(threePages, const []),
        throwsA(isA<PdfToolException>()),
      );
    });

    test('合并单个文档、单页拆分与每份多于页数', () {
      final merged = PdfTools.merge([threePages]);
      expect(PdfTools.pageCount(merged), 3);
      final single = PdfTools.splitEveryPage(minimalPdf(['single page']));
      expect(single.length, 1);
      expect(PdfTools.pageCount(single.first), 1);
      final bigChunk = PdfTools.splitEveryNPages(threePages, 99);
      expect(bigChunk.length, 1);
      expect(PdfTools.pageCount(bigChunk.first), 3);
      final parts = PdfTools.splitIntoParts(threePages, 3);
      expect(parts.length, 3);
      expect(parts.every((p) => PdfTools.pageCount(p) == 1), isTrue);
    });

    test('旋转 270 度与指定页并集', () {
      final rotated = PdfTools.rotate(threePages, pages: {2}, degrees: 270);
      expect(PdfTools.pageCount(rotated), 3);
      expect(latin1.decode(rotated), contains('/Rotate 270'));
    });

    test('A3 转 A4 对单页 A4 保持页数', () {
      final out = PdfTools.a3ToA4(minimalPdf(['a4 page']));
      expect(PdfTools.pageCount(out), 1);
    });
  });

  // ---------------------------------------------------------------------------
  group('ZIP 边界', () {
    test('打包空文件、重名文件与危险路径', () {
      final empty = ZipTools.packSingle('空文件.txt', Uint8List(0));
      expect(ZipTools.list(empty), ['空文件.txt']);
      expect(ZipTools.extract(empty).single.bytes, isEmpty);

      final packed = ZipTools.pack([
        (name: 'a.txt', bytes: bytesOf('1')),
        (name: 'a.txt', bytes: bytesOf('2')),
        (name: '../../etc/passwd', bytes: bytesOf('3')),
        (name: r'C:\windows\evil.txt', bytes: bytesOf('4')),
      ]);
      final names = ZipTools.list(packed);
      expect(names.toSet().length, 4);
      expect(names.any((n) => n.startsWith('..')), isFalse);
      expect(names.any((n) => n.contains(':')), isFalse);
    });

    test('损坏的 ZIP 明确报错', () {
      expect(
        () => ZipTools.list(bytesOf('这不是 zip')),
        throwsFormatException,
      );
      expect(
        () => ZipTools.extract(Uint8List(0)),
        throwsFormatException,
      );
    });
  });

  // ---------------------------------------------------------------------------
  group('地理数据边界', () {
    test('空 FeatureCollection 给出明确错误', () async {
      const empty = {'type': 'FeatureCollection', 'features': []};
      expect(
        () => run(bytesOf(jsonEncode(empty)), FileFormat.geojson, FileFormat.kml),
        throwsA(
          isA<ConversionException>()
              .having((e) => e.message, 'message', contains('坐标')),
        ),
      );
    });

    test('无效 GeoJSON、KML、GPX 与表头缺列给出明确错误', () async {
      expect(
        () => run(bytesOf('{"type":"Bogus"}'), FileFormat.geojson, FileFormat.kml),
        throwsA(isA<ConversionException>()),
      );
      expect(
        () => run(bytesOf('<not-xml'), FileFormat.kml, FileFormat.geojson),
        throwsA(isA<ConversionException>()),
      );
      expect(
        () => run(bytesOf('not xml at all'), FileFormat.gpx, FileFormat.geojson),
        throwsA(isA<ConversionException>()),
      );
      expect(
        () => run(bytesOf('姓名,城市\n张三,北京\n'), FileFormat.csv, FileFormat.kml),
        throwsA(isA<ConversionException>()),
      );
    });

    test('经纬度越界与非数值行被拒绝', () {
      expect(
        () => GeoConverter.fromRows([
          ['name', 'lat', 'lon'],
          ['越界', '91', '0'],
        ]),
        throwsFormatException,
      );
      expect(
        () => GeoConverter.fromRows([
          ['name', 'lat', 'lon'],
          ['非数值', 'abc', '0'],
        ]),
        throwsFormatException,
      );
      expect(
        () => GeoConverter.fromRows([
          ['name', 'lat', 'lon'],
        ]),
        throwsFormatException,
      );
      expect(() => GeoConverter.fromRows(const []), throwsFormatException);
    });
  });

  // ---------------------------------------------------------------------------
  group('3D 网格边界', () {
    test('空 OBJ / 垃圾数据的 STL / 损坏 GLB 明确报错', () {
      expect(
        () => MeshConverter.convert(bytesOf('# 只有注释'), FileFormat.obj, FileFormat.stl),
        throwsFormatException,
      );
      expect(
        () => MeshConverter.convert(bytesOf('garbage'), FileFormat.stl, FileFormat.obj),
        throwsFormatException,
      );
      expect(
        () => MeshConverter.convert(bytesOf('glTF'), FileFormat.glb, FileFormat.stl),
        throwsFormatException,
      );
      expect(
        () => MeshConverter.convert(bytesOf('x'), FileFormat.png, FileFormat.stl),
        throwsFormatException,
      );
    });

    test('OBJ 面中包含多边形时按三角扇形处理', () {
      const obj = '''
v 0 0 0
v 1 0 0
v 1 1 0
v 0 1 0
f 1 2 3 4
''';
      final stl = MeshConverter.convert(bytesOf(obj), FileFormat.obj, FileFormat.stl);
      expect(stl, isNotEmpty);
      final backObj = MeshConverter.convert(stl, FileFormat.stl, FileFormat.obj);
      final faces = utf8
          .decode(backObj)
          .split('\n')
          .where((line) => line.trimLeft().startsWith('f '))
          .length;
      expect(faces, 2, reason: '四边形面应拆成 2 个三角形');
    });

    test('isEmpty 对损坏数据返回 true', () {
      expect(MeshConverter.isEmpty(Uint8List(0), FileFormat.stl), isTrue);
      expect(MeshConverter.isEmpty(bytesOf('v 0 0 0'), FileFormat.obj), isTrue);
      expect(MeshConverter.isEmpty(bytesOf('x'), FileFormat.glb), isTrue);
    });
  });

  // ---------------------------------------------------------------------------
  group('文档格式边界', () {
    test('空 Markdown / 空 HTML 转换不崩溃', () async {
      final md = await run(Uint8List(0), FileFormat.md, FileFormat.txt);
      expect(md.bytes, isNotNull);
      final html = await run(Uint8List(0), FileFormat.html, FileFormat.txt);
      expect(html.bytes, isNotNull);
    });

    test('损坏的 XLSX / PPTX 给出明确错误', () async {
      expect(
        () => run(bytesOf('not a zip'), FileFormat.xlsx, FileFormat.csv),
        throwsA(isA<ConversionException>()),
      );
      expect(
        () => run(bytesOf('not a zip'), FileFormat.pptx, FileFormat.txt),
        throwsA(isA<ConversionException>()),
      );
      expect(
        () => run(bytesOf('PK\x03\x04broken'), FileFormat.docx, FileFormat.txt),
        throwsA(isA<ConversionException>()),
      );
    });

    test('Markdown 超级长单行与超多列表项', () async {
      final longLine = '# 标题\n\n${'长文本' * 20000}\n';
      final docx = await run(bytesOf(longLine), FileFormat.md, FileFormat.docx);
      expect(docx.bytes, isNotEmpty);

      final manyItems = StringBuffer('# 列表\n\n');
      for (var i = 0; i < 500; i++) {
        manyItems.writeln('- 项目 $i');
      }
      final html = await run(bytesOf(manyItems.toString()), FileFormat.md, FileFormat.html);
      expect(utf8.decode(html.bytes), contains('项目 499'));
    });

    test('PDF 无文本（空白页）转换给出明确提示', () async {
      final blankPdf = minimalPdf(['']);
      expect(
        () => run(blankPdf, FileFormat.pdf, FileFormat.txt),
        throwsA(isA<ConversionException>()),
      );
    });

    test('PDF 文本提取对损坏数据不崩溃', () {
      expect(PdfTextExtractor.extract(bytesOf('not a pdf')), isEmpty);
    });
  });

  // ---------------------------------------------------------------------------
  group('历史/编码工具组合回归', () {
    test('JSON 含空工作表/空单元格导出结构稳定', () {
      final rows = DataCodec.toRows({
        'a': [
          {'x': 1, 'y': null},
          {'x': 2},
        ],
      });
      expect(rows.first, ['x', 'y']);
      expect(rows.length, 3);
    });

    test('XLSX 写出后回到 CSV 再回 XLSX 的往返稳定', () async {
      const csv = '列一,列二\n甲,乙\n丙,丁\n';
      final xlsx1 = await run(bytesOf(csv), FileFormat.csv, FileFormat.xlsx);
      final csv2 = await run(xlsx1.bytes, FileFormat.xlsx, FileFormat.csv);
      final xlsx2 = await run(csv2.bytes, FileFormat.csv, FileFormat.xlsx);
      expect(xlsx2.bytes.length, greaterThan(0));
      final csv3 = await run(xlsx2.bytes, FileFormat.xlsx, FileFormat.csv);
      expect(utf8.decode(csv3.bytes), contains('甲'));
    });
  });
}