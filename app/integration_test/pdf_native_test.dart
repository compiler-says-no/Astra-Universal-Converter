import 'dart:convert';
import 'dart:io';

import 'package:converter_core/converter_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:universal_converter/src/services/conversion_service.dart';

/// macOS 端到端验证：PDFKit 压缩/加密/解密/页面渲染，ImageIO HEIC 解码。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<Uint8List> asset(String name) async {
    final data =
        await rootBundle.load('packages/converter_core/assets/fonts/$name');
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }

  testWidgets('PDF 压缩、加密、解密与页面预览', (tester) async {
    final regular = await asset('LXGWWenKaiLite-Regular.ttf');
    final bold = await asset('LXGWWenKaiLite-Medium.ttf');
    final pdf = await Converter.convert(
      input: Uint8List.fromList(
        utf8.encode('# 标题\n\n第一段正文，用于验证 PDF 工具箱。\n'),
      ),
      source: FileFormat.md,
      target: FileFormat.pdf,
      sourceFileName: 'sample.md',
      pdfFontBytes: regular,
      pdfBoldFontBytes: bold,
    );
    expect(pdf.bytes, isNotEmpty);

    final compressed = await ConversionService.compressPdf(pdf.bytes);
    expect(compressed, isNotEmpty);

    final encrypted = await ConversionService.encryptPdf(
      pdf.bytes,
      userPassword: '123456',
      ownerPassword: 'owner',
    );
    expect(encrypted, isNotEmpty);

    final decrypted = await ConversionService.decryptPdf(
      encrypted,
      password: '123456',
    );
    expect(decrypted, isNotEmpty);

    final page = await ConversionService.renderPdfPage(
      pdf.bytes,
      index: 0,
      width: 320,
    );
    expect(page.length, greaterThan(100));
    expect(page.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
  });

  testWidgets('ImageIO 解码 HEIC', (tester) async {
    final folder = Directory('/tmp/uc_pdf_native');
    if (!folder.existsSync()) folder.createSync(recursive: true);
    final png = File('${folder.path}/source.png');
    await png.writeAsBytes(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
        'z8DwHwAFAAH/q842iQAAAABJRU5ErkJggg==',
      ),
    );
    final heic = File('${folder.path}/source.heic');
    final convert = await Process.run('sips', [
      '-s',
      'format',
      'heic',
      png.path,
      '--out',
      heic.path,
    ]);
    if (convert.exitCode != 0 || !heic.existsSync()) {
      // 老系统或 sips 不支持 HEIC 时跳过，而不是误报失败。
      return;
    }
    final decoded = await ConversionService.decodeImageWithNative(
      await heic.readAsBytes(),
    );
    expect(decoded.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
  });
}
