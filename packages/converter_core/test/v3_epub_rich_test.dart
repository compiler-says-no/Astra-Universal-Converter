import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:converter_core/converter_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  group('EPUB 图片与样式', () {
    test('Data URI 图片写入 EPUB 并可在 docx/html 中还原', () async {
      final png = _pngBytes();
      final markdown = '# 第一章\n\n'
          '![示意图](data:image/png;base64,${base64Encode(png)})\n\n'
          '正文内容。';

      final epub = await Converter.convert(
        input: Uint8List.fromList(utf8.encode(markdown)),
        source: FileFormat.md,
        target: FileFormat.epub,
        sourceFileName: '带图文档.md',
      );

      final archive = ZipDecoder().decodeBytes(epub.bytes);
      final imageEntry = _findEntry(archive, 'OEBPS/images/image1.png');
      expect(imageEntry, isNotNull);
      expect(imageEntry!.content, png);

      final opf = _entryText(archive, 'OEBPS/content.opf');
      expect(opf, contains('href="images/image1.png"'));
      expect(opf, contains('media-type="image/png"'));

      final chapter = _entryText(archive, 'OEBPS/chapter1.xhtml');
      expect(chapter, contains('<figure class="image">'));
      expect(chapter, contains('<img src="images/image1.png" alt="示意图"/>'));

      final docx = await Converter.convert(
        input: epub.bytes,
        source: FileFormat.epub,
        target: FileFormat.docx,
        sourceFileName: 'book.epub',
      );
      final docxArchive = ZipDecoder().decodeBytes(docx.bytes);
      expect(
        docxArchive.files.any((file) => file.name == 'word/media/image1.png'),
        isTrue,
      );
      final documentXml = _entryText(docxArchive, 'word/document.xml');
      expect(documentXml, contains('r:embed="rIdImg1"'));
      expect(documentXml, contains('<wp:extent'));
      expect(
        _entryText(docxArchive, '[Content_Types].xml'),
        contains('ContentType="image/png"'),
      );

      final html = await Converter.convert(
        input: epub.bytes,
        source: FileFormat.epub,
        target: FileFormat.html,
        sourceFileName: 'book.epub',
      );
      final htmlText = utf8.decode(html.bytes);
      expect(htmlText, contains('data:image/png;base64,'));
      expect(htmlText, contains('alt="示意图"'));
    });

    test('HTML 的类样式、行内样式与语义标签能写入 EPUB', () async {
      const html = '''
<html><head><style>
p { font-size: 18px; }
.center { text-align: center; color: #ff0000; font-weight: bold; }
</style></head>
<body>
<p class="center" style="text-indent:2em">居中<u>下划线</u><sup>注</sup><s>删除</s><span style="background-color:#fff176">高亮</span></p>
</body></html>
''';

      final epub = await Converter.convert(
        input: Uint8List.fromList(utf8.encode(html)),
        source: FileFormat.html,
        target: FileFormat.epub,
        sourceFileName: '样式.html',
      );
      final chapter = _entryText(ZipDecoder().decodeBytes(epub.bytes), 'OEBPS/chapter1.xhtml');

      expect(chapter, contains('style="text-align:center;text-indent:2em"'));
      expect(chapter, contains('<u><strong>下划线</strong></u>'));
      expect(chapter, contains('<sup><strong>注</strong></sup>'));
      expect(chapter, contains('<s><strong>删除</strong></s>'));
      expect(chapter, contains('color:#ff0000'));
      expect(chapter, contains('font-size:18px'));
      expect(chapter, contains('background-color:#fff176'));
      expect(chapter, contains('<strong>'));

      final back = await Converter.convert(
        input: epub.bytes,
        source: FileFormat.epub,
        target: FileFormat.html,
        sourceFileName: 'book.epub',
      );
      final backHtml = utf8.decode(back.bytes);
      expect(backHtml, contains('text-align:center'));
      expect(backHtml, contains('text-indent:2em'));
      expect(backHtml, contains('<u><strong>下划线</strong></u>'));
      expect(backHtml, contains('<sup><strong>注</strong></sup>'));
    });

    test('读取外部 CSS、相对路径图片与封面', () async {
      final png = _pngBytes();
      final cover = _pngBytes(color: img.ColorRgba8(200, 80, 40, 255), width: 8, height: 5);
      final epubBytes = _buildEpub(cover, png);

      final html = await Converter.convert(
        input: epubBytes,
        source: FileFormat.epub,
        target: FileFormat.html,
        sourceFileName: 'book.epub',
      );
      final htmlText = utf8.decode(html.bytes);

      expect(htmlText, contains('text-align:center'));
      expect(htmlText, contains('color:#3366cc'));
      expect(htmlText, contains('<em>'));
      expect(htmlText, contains('<u><em>下划线</em></u>'));
      expect(htmlText, contains('<sup><em>1</em></sup>'));
      expect(htmlText, contains('text-indent:2em'));
      expect(htmlText, contains('alt="封面"'));
      expect(htmlText, contains('alt="插图"'));
      expect(htmlText, contains('width:120px'));
      // 封面 + 正文插图各一张。
      expect(RegExp('data:image/png;base64,').allMatches(htmlText).length, 2);

      final text = await Converter.convert(
        input: epubBytes,
        source: FileFormat.epub,
        target: FileFormat.txt,
        sourceFileName: 'book.epub',
      );
      final plain = utf8.decode(text.bytes);
      expect(plain, contains('蓝色斜体'));
      expect(plain, contains('[图片：封面]'));
      expect(plain, contains('[图片：插图]'));
    });

    test('HTML → DOCX 保留图片、颜色、下划线与上下标', () async {
      final png = _pngBytes();
      final html = '''
<html><body>
<p style="text-align:center">重点<u>下划线</u><sup>注</sup>
<img src="data:image/png;base64,${base64Encode(png)}" alt="插图" width="90"/></p>
</body></html>
''';

      final docx = await Converter.convert(
        input: Uint8List.fromList(utf8.encode(html)),
        source: FileFormat.html,
        target: FileFormat.docx,
        sourceFileName: '图文.html',
      );
      final archive = ZipDecoder().decodeBytes(docx.bytes);
      expect(archive.files.any((file) => file.name == 'word/media/image1.png'), isTrue);
      final xml = _entryText(archive, 'word/document.xml');
      expect(xml, contains('<w:jc w:val="center"/>'));
      expect(xml, contains('<w:u w:val="single"/>'));
      expect(xml, contains('<w:vertAlign w:val="superscript"/>'));
      expect(xml, contains('<w:drawing>'));

      final back = await Converter.convert(
        input: docx.bytes,
        source: FileFormat.docx,
        target: FileFormat.html,
        sourceFileName: '图文.docx',
      );
      final backHtml = utf8.decode(back.bytes);
      expect(backHtml, contains('data:image/png;base64,'));
      expect(backHtml, contains('<u>下划线</u>'));
      expect(backHtml, contains('<sup>注</sup>'));
      expect(backHtml, contains('text-align:center'));
    });
  });
}

Uint8List _pngBytes({
  img.Color? color,
  int width = 6,
  int height = 4,
}) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: color ?? img.ColorRgba8(40, 120, 220, 255));
  return Uint8List.fromList(img.encodePng(image));
}

String _entryText(Archive archive, String name) {
  final file = _findEntry(archive, name);
  expect(file, isNotNull, reason: '缺少 $name');
  return utf8.decode(file!.content);
}

ArchiveFile? _findEntry(Archive archive, String name) {
  for (final file in archive.files) {
    if (file.name == name) return file;
  }
  return null;
}

Uint8List _buildEpub(Uint8List cover, Uint8List picture) {
  const container = '''
<?xml version="1.0" encoding="utf-8"?>
<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
''';

  const opf = '''
<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="bookid">test-book</dc:identifier>
    <dc:title>样式测试书</dc:title>
    <dc:language>zh-CN</dc:language>
  </metadata>
  <manifest>
    <item id="ch1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="css" href="style.css" media-type="text/css"/>
    <item id="pic" href="images/pic.png" media-type="image/png"/>
    <item id="cover" href="images/cover.png" media-type="image/png" properties="cover-image"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
  </spine>
</package>
''';

  const css = '''
.center { text-align: center; color: #3366cc; font-style: italic; }
.indent { text-indent: 2em; }
''';

  const chapter = '''
<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
  <title>第一章</title>
  <link rel="stylesheet" type="text/css" href="../style.css"/>
</head>
<body>
  <h1>第一章</h1>
  <p class="center">蓝色斜体<u>下划线</u><sup>1</sup></p>
  <p class="indent">缩进段落</p>
  <div><img src="../images/pic.png" alt="插图" width="120"/></div>
</body>
</html>
''';

  final archive = Archive();
  void add(String name, List<int> bytes, {bool store = false}) {
    final file = ArchiveFile.bytes(name, bytes);
    if (store) file.compression = CompressionType.none;
    archive.addFile(file);
  }

  add('mimetype', utf8.encode('application/epub+zip'), store: true);
  add('META-INF/container.xml', utf8.encode(container));
  add('OEBPS/content.opf', utf8.encode(opf));
  add('OEBPS/style.css', utf8.encode(css));
  add('OEBPS/text/ch1.xhtml', utf8.encode(chapter));
  add('OEBPS/images/pic.png', picture);
  add('OEBPS/images/cover.png', cover);
  return Uint8List.fromList(ZipEncoder().encode(archive));
}
