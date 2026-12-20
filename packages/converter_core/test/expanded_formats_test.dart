import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:converter_core/converter_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  group('结构化数据', () {
    final csv = Uint8List.fromList(utf8.encode('name,age\n张三,20\n李四,31\n'));

    test('CSV → JSON / YAML / TOML / XML → CSV', () async {
      final json = await Converter.convert(
        input: csv,
        source: FileFormat.csv,
        target: FileFormat.json,
        sourceFileName: 'people.csv',
      );
      final decoded = jsonDecode(utf8.decode(json.bytes)) as List;
      expect(decoded.length, 2);
      expect((decoded.first as Map)['name'], '张三');

      final yaml = await Converter.convert(
        input: json.bytes,
        source: FileFormat.json,
        target: FileFormat.yaml,
        sourceFileName: 'people.json',
      );
      final yamlText = utf8.decode(yaml.bytes);
      expect(yamlText, contains('张三'));
      expect(DataCodec.parse(yaml.bytes, FileFormat.yaml), decoded);

      final toml = await Converter.convert(
        input: json.bytes,
        source: FileFormat.json,
        target: FileFormat.toml,
        sourceFileName: 'people.json',
      );
      final tomlParsed = TomlCodec.parse(utf8.decode(toml.bytes));
      expect((tomlParsed['value'] as List).first['name'], '张三');

      final xml = await Converter.convert(
        input: json.bytes,
        source: FileFormat.json,
        target: FileFormat.xml,
        sourceFileName: 'people.json',
      );
      expect(utf8.decode(xml.bytes), contains('张三'));

      final back = await Converter.convert(
        input: xml.bytes,
        source: FileFormat.xml,
        target: FileFormat.csv,
        sourceFileName: 'people.xml',
      );
      expect(utf8.decode(back.bytes), contains('张三'));
    });

    test('损坏的 JSON 给出明确错误', () async {
      await expectLater(
        Converter.convert(
          input: Uint8List.fromList(utf8.encode('{broken')),
          source: FileFormat.json,
          target: FileFormat.csv,
          sourceFileName: 'bad.json',
        ),
        throwsA(isA<ConversionException>()),
      );
    });
  });

  group('地理数据', () {
    final geojson = Uint8List.fromList(utf8.encode(jsonEncode({
      'type': 'FeatureCollection',
      'features': [
        {
          'type': 'Feature',
          'properties': {'name': '西湖', 'description': '杭州'},
          'geometry': {
            'type': 'Point',
            'coordinates': [120.15, 30.25],
          },
        },
      ],
    })));

    test('GeoJSON → KML → GPX → CSV', () async {
      final kml = await Converter.convert(
        input: geojson,
        source: FileFormat.geojson,
        target: FileFormat.kml,
        sourceFileName: 'points.geojson',
      );
      expect(utf8.decode(kml.bytes), contains('西湖'));

      final gpx = await Converter.convert(
        input: kml.bytes,
        source: FileFormat.kml,
        target: FileFormat.gpx,
        sourceFileName: 'points.kml',
      );
      expect(utf8.decode(gpx.bytes), contains('120.15'));

      final csv = await Converter.convert(
        input: gpx.bytes,
        source: FileFormat.gpx,
        target: FileFormat.csv,
        sourceFileName: 'points.gpx',
      );
      final text = utf8.decode(csv.bytes);
      expect(text, contains('西湖'));
      expect(text, contains('30.25'));
    });

    test('CSV 缺少经纬度列时明确报错', () async {
      await expectLater(
        Converter.convert(
          input: Uint8List.fromList(utf8.encode('name,value\nA,1\n')),
          source: FileFormat.csv,
          target: FileFormat.kml,
          sourceFileName: 'bad.csv',
        ),
        throwsA(isA<ConversionException>()),
      );
    });
  });

  group('3D 网格', () {
    final stl = Uint8List.fromList(utf8.encode('''
solid test
facet normal 0 0 1
outer loop
vertex 0 0 0
vertex 1 0 0
vertex 0 1 0
endloop
endfacet
facet normal 0 0 1
outer loop
vertex 1 0 0
vertex 1 1 0
vertex 0 1 0
endloop
endfacet
endsolid test
'''));

    test('STL → OBJ → GLB → STL 保留三角面数量', () async {
      final obj = await Converter.convert(
        input: stl,
        source: FileFormat.stl,
        target: FileFormat.obj,
        sourceFileName: 'tri.stl',
      );
      expect(utf8.decode(obj.bytes).split('\nf ').length - 1, 2);

      final glb = await Converter.convert(
        input: obj.bytes,
        source: FileFormat.obj,
        target: FileFormat.glb,
        sourceFileName: 'tri.obj',
      );
      expect(String.fromCharCodes(glb.bytes.sublist(0, 4)), 'glTF');

      final back = await Converter.convert(
        input: glb.bytes,
        source: FileFormat.glb,
        target: FileFormat.stl,
        sourceFileName: 'tri.glb',
      );
      expect(utf8.decode(back.bytes).split('facet normal').length - 1, 2);
    });
  });

  group('ZIP', () {
    test('文件 → ZIP → 解压往返一致', () async {
      final source = Uint8List.fromList(utf8.encode('hello zip'));
      final zip = await Converter.convert(
        input: source,
        source: FileFormat.txt,
        target: FileFormat.zip,
        sourceFileName: 'note.txt',
      );
      expect(zip.bytes.sublist(0, 2), [0x50, 0x4B]);
      final entries = ZipTools.extract(zip.bytes);
      expect(entries.length, 1);
      expect(entries.first.name, 'note.txt');
      expect(utf8.decode(entries.first.bytes), 'hello zip');
    });

    test('解压路径清洗掉越界目录', () {
      final zip = ZipTools.pack([
        (name: '../../evil.txt', bytes: Uint8List.fromList([1, 2])),
      ]);
      final entries = ZipTools.extract(zip);
      expect(entries.first.name, 'evil.txt');
    });
  });

  group('图片裁剪与灰度', () {
    test('裁剪尺寸与灰度生效', () async {
      final source = img.Image(width: 100, height: 80);
      img.fill(source, color: img.ColorRgb8(255, 0, 0));
      final png = Uint8List.fromList(img.encodePng(source));

      final cropped = await Converter.convert(
        input: png,
        source: FileFormat.png,
        target: FileFormat.jpg,
        sourceFileName: 'red.png',
        options: const ConversionOptions(
          imageCrop: ImageCrop(left: 0, top: 0, right: 0.5, bottom: 0.5),
          imageGrayscale: true,
        ),
      );
      final decoded = img.decodeImage(cropped.bytes)!;
      expect(decoded.width, 50);
      expect(decoded.height, 40);
      final pixel = decoded.getPixel(10, 10);
      expect((pixel.r - pixel.g).abs(), lessThanOrEqualTo(3));
      expect((pixel.g - pixel.b).abs(), lessThanOrEqualTo(3));
    });
  });

  group('PDF 工具扩展', () {
    test('提取页面、每 N 页拆分、等分拆分', () async {
      final font =
          File('assets/fonts/LXGWWenKaiLite-Regular.ttf').readAsBytesSync();
      final boldFont =
          File('assets/fonts/LXGWWenKaiLite-Medium.ttf').readAsBytesSync();
      final pages = <Uint8List>[];
      for (var i = 0; i < 5; i++) {
        final pdf = await Converter.convert(
          input: Uint8List.fromList(utf8.encode('page $i')),
          source: FileFormat.txt,
          target: FileFormat.pdf,
          sourceFileName: 'p$i.txt',
          pdfFontBytes: font,
          pdfBoldFontBytes: boldFont,
        );
        pages.add(pdf.bytes);
      }
      final merged = PdfTools.merge(pages);
      expect(PdfTools.pageCount(merged), 5);

      final extracted = PdfTools.extract(merged, const [PdfPageRange(1, 2), PdfPageRange(5, 5)]);
      expect(PdfTools.pageCount(extracted), 3);

      final everyTwo = PdfTools.splitEveryNPages(merged, 2);
      expect(everyTwo.map(PdfTools.pageCount).toList(), [2, 2, 1]);

      final parts = PdfTools.splitIntoParts(merged, 3);
      expect(parts.map(PdfTools.pageCount).toList(), [2, 2, 1]);

      expect(
        () => PdfTools.extract(merged, const [PdfPageRange(4, 9)]),
        throwsA(isA<PdfToolException>()),
      );
    });
  });
}
