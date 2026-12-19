import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:converter_core/converter_core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CSS 组合与伪类选择器', () {
    test('子代、相邻兄弟、nth-child、属性与 :not 依优先级生效', () async {
      const html = '''
<html><head><style>
p { color: #999999; }
div > p { color: #112233; }
div p + p { font-size: 15px; }
p:first-child { text-align: center; }
p[data-role="note"] { color: #445566; }
p:not(.plain) { font-style: italic; }
li:nth-child(2) { font-weight: bold; }
.highlight { color: #ff0000; }
#special { color: #00ff00; }
</style></head>
<body>
<div>
  <p>第一段</p>
  <p data-role="note">第二段<span class="highlight">高亮</span></p>
</div>
<ul><li>甲</li><li>乙</li><li>丙</li></ul>
<p id="special" class="plain">特殊</p>
</body></html>
''';

      final epub = await Converter.convert(
        input: Uint8List.fromList(utf8.encode(html)),
        source: FileFormat.html,
        target: FileFormat.epub,
        sourceFileName: '选择器.html',
      );
      final chapter =
          _entryText(ZipDecoder().decodeBytes(epub.bytes), 'OEBPS/chapter1.xhtml');

      // p:first-child 居中对齐；div > p 的深色优先于 p。
      expect(chapter, contains('style="text-align:center"'));
      expect(chapter, contains('color:#112233'));
      expect(chapter, isNot(contains('color:#999999')));
      // 相邻兄弟 + 属性选择器 + 伪类。
      expect(chapter, contains('color:#445566'));
      expect(chapter, contains('font-size:15px'));
      expect(chapter, contains('<em>'));
      // li:nth-child(2) 加粗。
      expect(chapter, contains('<strong>乙</strong>'));
      expect(chapter, isNot(contains('<strong>甲</strong>')));
      expect(chapter, isNot(contains('<strong>丙</strong>')));
      // id 选择器优先级最高，且 :not(.plain) 不命中。
      expect(chapter, contains('color:#00ff00'));
      expect(chapter, contains('color:#ff0000'));
    });

    test('通用兄弟 ~ 与 :nth-of-type / :only-child', () async {
      const html = '''
<html><head><style>
h2 ~ p { color: #334455; }
p:nth-of-type(2) { font-weight: bold; }
div:only-child { color: #778899; }
</style></head>
<body>
<div>
  <h2>小标题</h2>
  <p>第一段</p>
  <p>第二段</p>
</div>
</body></html>
''';
      final epub = await Converter.convert(
        input: Uint8List.fromList(utf8.encode(html)),
        source: FileFormat.html,
        target: FileFormat.epub,
        sourceFileName: '兄弟选择器.html',
      );
      final chapter =
          _entryText(ZipDecoder().decodeBytes(epub.bytes), 'OEBPS/chapter1.xhtml');
      expect(chapter, contains('color:#334455'));
      expect(chapter, contains('<strong>第二段</strong>'));
      expect(chapter, isNot(contains('<strong>第一段</strong>')));
      expect(chapter, contains('color:#778899'));
    });
  });

  group('EPUB 脚注', () {
    test('EPUB3 noteref + aside 转为上标引用与文末注', () async {
      final epubBytes = _buildEpub(
        title: '脚注测试',
        chapter: '''
<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>第一章</title></head>
<body>
  <h1>第一章</h1>
  <p>正文中引用<sup><a epub:type="noteref" href="#fn1" id="r1">1</a></sup>并继续。</p>
  <aside epub:type="footnote" id="fn1"><p>这是脚注内容。</p></aside>
</body>
</html>
''',
      );

      final html = await Converter.convert(
        input: epubBytes,
        source: FileFormat.epub,
        target: FileFormat.html,
        sourceFileName: 'book.epub',
      );
      final htmlText = utf8.decode(html.bytes);
      expect(htmlText, contains('<sup><a href="#fn-1" id="fnref-1">1</a></sup>'));
      expect(htmlText, contains('<div class="footnote" id="fn-1">'));
      expect(htmlText, contains('这是脚注内容。'));
      expect(
        html.warnings.any((warning) => warning.contains('脚注')),
        isTrue,
      );

      final markdown = await Converter.convert(
        input: epubBytes,
        source: FileFormat.epub,
        target: FileFormat.md,
        sourceFileName: 'book.epub',
      );
      final markdownText = utf8.decode(markdown.bytes);
      expect(markdownText, contains('[^1]'));
      expect(markdownText, contains('[^1]: 这是脚注内容。'));

      final roundTrip = await Converter.convert(
        input: Uint8List.fromList(utf8.encode('''
<html><body>
<h1>第一章</h1>
<p>正文中引用<sup><a epub:type="noteref" href="#fn1" id="r1">1</a></sup>并继续。</p>
<aside epub:type="footnote" id="fn1"><p>这是脚注内容。</p></aside>
</body></html>
''')),
        source: FileFormat.html,
        target: FileFormat.epub,
        sourceFileName: '脚注.html',
      );
      final chapter = _entryText(
        ZipDecoder().decodeBytes(roundTrip.bytes),
        'OEBPS/chapter1.xhtml',
      );
      expect(chapter, contains('epub:type="noteref"'));
      expect(chapter, contains('href="#fn-1"'));
      expect(chapter, contains('epub:type="footnote"'));
      expect(chapter, contains('id="fn-1"'));
      expect(chapter, contains('这是脚注内容。'));
    });

    test('EPUB2 class="footnotes" 的 li 脚注同样识别', () async {
      final epubBytes = _buildEpub(
        title: '旧版脚注',
        chapter: '''
<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>第一章</title></head>
<body>
  <h1>第一章</h1>
  <p>带脚注的段落<a href="#fn2" class="noteref">[2]</a>结束。</p>
  <div class="footnotes">
    <hr/>
    <ol><li id="fn2"><p>旧版脚注文本。</p></li></ol>
  </div>
</body>
</html>
''',
      );

      final text = await Converter.convert(
        input: epubBytes,
        source: FileFormat.epub,
        target: FileFormat.txt,
        sourceFileName: 'book.epub',
      );
      final plain = utf8.decode(text.bytes);
      expect(plain, contains('带脚注的段落1结束。'));
      expect(plain, contains('[脚注 1] 旧版脚注文本。'));
      // 脚注正文不应在正文位置重复出现两次。
      expect(RegExp('旧版脚注文本。').allMatches(plain).length, 1);
    });
  });

  group('脚本与 DRM', () {
    test('脚本只检测不执行，并给出提示', () async {
      const html = '''
<html><body>
<p>正文</p>
<script>alert('x')</script>
<script src="app.js"></script>
</body></html>
''';
      final result = await Converter.convert(
        input: Uint8List.fromList(utf8.encode(html)),
        source: FileFormat.html,
        target: FileFormat.epub,
        sourceFileName: '带脚本.html',
      );
      final output = _entryText(
        ZipDecoder().decodeBytes(result.bytes),
        'OEBPS/chapter1.xhtml',
      );
      expect(output, isNot(contains('<script')));
      expect(output, isNot(contains('alert')));
      expect(
        result.warnings.any((warning) => warning.contains('检测到 2 个脚本')),
        isTrue,
      );
    });

    test('检测到内容加密时明确拒绝，不做解密', () async {
      final epubBytes = _buildEpub(
        chapter: _simpleChapter('正文'),
        encryption: '''
<?xml version="1.0" encoding="utf-8"?>
<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
            xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes256-cbc"/>
    <enc:CipherData><enc:CipherReference URI="OEBPS/text/ch1.xhtml"/></enc:CipherData>
  </enc:EncryptedData>
</encryption>
''',
      );
      await expectLater(
        Converter.convert(
          input: epubBytes,
          source: FileFormat.epub,
          target: FileFormat.html,
          sourceFileName: 'protected.epub',
        ),
        throwsA(predicate((error) =>
            error is ConversionException && error.message.contains('DRM'))),
      );
    });

    test('仅字体混淆的 EPUB 可以读取，并提示忽略字体', () async {
      final epubBytes = _buildEpub(
        chapter: _simpleChapter('可读正文'),
        assets: [
          _Asset('fonts/book.otf', utf8.encode('fake-font'), 'font/otf', 'font1'),
        ],
        encryption: '''
<?xml version="1.0" encoding="utf-8"?>
<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
            xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>
    <enc:CipherData><enc:CipherReference URI="OEBPS/fonts/book.otf"/></enc:CipherData>
  </enc:EncryptedData>
</encryption>
''',
      );
      final result = await Converter.convert(
        input: epubBytes,
        source: FileFormat.epub,
        target: FileFormat.txt,
        sourceFileName: 'obfuscated.epub',
      );
      expect(utf8.decode(result.bytes), contains('可读正文'));
      expect(
        result.warnings.any((warning) => warning.contains('字体经过混淆保护')),
        isTrue,
      );
    });

    test('rights.xml 视为 DRM 并拒绝', () async {
      final epubBytes = _buildEpub(
        chapter: _simpleChapter('正文'),
        rights: true,
      );
      await expectLater(
        Converter.convert(
          input: epubBytes,
          source: FileFormat.epub,
          target: FileFormat.txt,
          sourceFileName: 'rights.epub',
        ),
        throwsA(isA<ConversionException>()),
      );
    });
  });

  group('EPUB 音视频', () {
    final mp3 = Uint8List.fromList([0x49, 0x44, 0x33, 1, 2, 3, 4, 5]);
    final mp4 = Uint8List.fromList([0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, 9, 9]);

    test('读取 audio/video 并写入 HTML、TXT、DOCX', () async {
      final epubBytes = _buildEpub(
        title: '媒体书',
        chapter: '''
<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>第一章</title></head>
<body>
  <h1>第一章</h1>
  <p>下面有声音和画面。</p>
  <audio src="../media/a.mp3" title="开场音乐"></audio>
  <video src="../media/v.mp4" title="片头"><source src="../media/v.mp4" type="video/mp4"/></video>
</body>
</html>
''',
        assets: [
          _Asset('media/a.mp3', mp3, 'audio/mpeg', 'audio1'),
          _Asset('media/v.mp4', mp4, 'video/mp4', 'video1'),
        ],
      );

      final html = await Converter.convert(
        input: epubBytes,
        source: FileFormat.epub,
        target: FileFormat.html,
        sourceFileName: 'media.epub',
      );
      final htmlText = utf8.decode(html.bytes);
      expect(htmlText, contains('data:audio/mpeg;base64,'));
      expect(htmlText, contains('data:video/mp4;base64,'));
      expect(htmlText, contains('音频：开场音乐'));
      expect(htmlText, contains('视频：片头'));

      final text = await Converter.convert(
        input: epubBytes,
        source: FileFormat.epub,
        target: FileFormat.txt,
        sourceFileName: 'media.epub',
      );
      final plain = utf8.decode(text.bytes);
      expect(plain, contains('[音频：开场音乐]'));
      expect(plain, contains('[视频：片头]'));

      final docx = await Converter.convert(
        input: epubBytes,
        source: FileFormat.epub,
        target: FileFormat.docx,
        sourceFileName: 'media.epub',
      );
      final documentXml =
          _entryText(ZipDecoder().decodeBytes(docx.bytes), 'word/document.xml');
      expect(documentXml, contains('音频：开场音乐'));
      expect(
        docx.warnings.any((warning) => warning.contains('音频/视频只在 EPUB')),
        isTrue,
      );
    });

    test('HTML 内嵌音视频写入 EPUB 并登记清单', () async {
      final html = '''
<html><body>
<h1>第一章</h1>
<audio src="data:audio/mpeg;base64,${base64Encode(mp3)}" title="开场音乐"></audio>
<video src="data:video/mp4;base64,${base64Encode(mp4)}" title="片头"></video>
</body></html>
''';
      final result = await Converter.convert(
        input: Uint8List.fromList(utf8.encode(html)),
        source: FileFormat.html,
        target: FileFormat.epub,
        sourceFileName: '媒体.html',
      );
      final archive = ZipDecoder().decodeBytes(result.bytes);
      final audioEntry = _findEntry(archive, 'OEBPS/media/media1.mp3');
      final videoEntry = _findEntry(archive, 'OEBPS/media/media2.mp4');
      expect(audioEntry, isNotNull);
      expect(videoEntry, isNotNull);
      expect(audioEntry!.content, mp3);
      expect(videoEntry!.content, mp4);

      final opf = _entryText(archive, 'OEBPS/content.opf');
      expect(opf, contains('media-type="audio/mpeg"'));
      expect(opf, contains('media-type="video/mp4"'));

      final chapter = _entryText(archive, 'OEBPS/chapter1.xhtml');
      expect(chapter, contains('<audio controls="controls" src="media/media1.mp3"'));
      expect(chapter, contains('<video controls="controls" src="media/media2.mp4"'));
      expect(chapter, contains('figcaption>音频：开场音乐</figcaption>'));
    });
  });
}

String _simpleChapter(String text) => '''
<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>第一章</title></head>
<body>
  <h1>第一章</h1>
  <p>$text</p>
</body>
</html>
''';

class _Asset {
  _Asset(this.path, this.bytes, this.mimeType, this.id);

  final String path;
  final List<int> bytes;
  final String mimeType;
  final String id;
}

Uint8List _buildEpub({
  String title = '测试书',
  required String chapter,
  List<_Asset> assets = const [],
  String? encryption,
  bool rights = false,
}) {
  const container = '''
<?xml version="1.0" encoding="utf-8"?>
<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>
''';

  final manifest = StringBuffer(
    '    <item id="ch1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>\n',
  );
  for (final asset in assets) {
    manifest.writeln(
      '    <item id="${asset.id}" href="${asset.path}" media-type="${asset.mimeType}"/>',
    );
  }

  final opf = '''
<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:identifier id="bookid">test-book</dc:identifier>
    <dc:title>$title</dc:title>
    <dc:language>zh-CN</dc:language>
  </metadata>
  <manifest>
$manifest  </manifest>
  <spine>
    <itemref idref="ch1"/>
  </spine>
</package>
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
  add('OEBPS/text/ch1.xhtml', utf8.encode(chapter));
  for (final asset in assets) {
    add('OEBPS/${asset.path}', asset.bytes);
  }
  if (encryption != null) {
    add('META-INF/encryption.xml', utf8.encode(encryption));
  }
  if (rights) {
    add('META-INF/rights.xml', utf8.encode('<rights/>'));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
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
