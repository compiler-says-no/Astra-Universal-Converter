import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:universal_converter/src/services/media_service.dart';

/// macOS 端到端验证：真实调用 Vision / AVFoundation / AudioToolbox。
/// 运行前先用 work/gen_media_fixtures.swift 生成 /tmp/uc_media 素材。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('OCR、音频转码、视频导出与提取音轨', (tester) async {
    final image = await MediaService.ocr(
      path: '/tmp/uc_media/still.png',
      language: 'zh',
    );
    expect(image.pages, 1);
    expect(image.text, isNotEmpty);
    // ignore: avoid_print
    print('图片 OCR：${image.text.replaceAll('\n', ' / ')}');

    final pdf = await MediaService.ocr(
      path: '/tmp/uc_media/scan.pdf',
      language: 'zh',
    );
    expect(pdf.pages, 1);
    expect(pdf.text, isNotEmpty);
    // ignore: avoid_print
    print('PDF OCR：${pdf.text.replaceAll('\n', ' / ')}');

    final audioOut = '/tmp/uc_media/out.m4a';
    await MediaService.convertAudio(
      input: '/System/Library/Sounds/Ping.aiff',
      output: audioOut,
      format: 'm4a',
      bitrate: 192000,
    );
    expect(File(audioOut).lengthSync(), greaterThan(1024));

    final wavOut = '/tmp/uc_media/out.wav';
    await MediaService.convertAudio(
      input: '/System/Library/Sounds/Ping.aiff',
      output: wavOut,
      format: 'wav',
      bitrate: 192000,
    );
    expect(File(wavOut).lengthSync(), greaterThan(1024));

    final probe = await MediaService.describe('/tmp/uc_media/sample.mp4');
    expect(probe.hasVideo, isTrue);
    expect(probe.hasAudio, isTrue);
    expect(probe.duration, greaterThan(0));

    final videoOut = '/tmp/uc_media/out.mp4';
    await MediaService.convertVideo(
      input: '/tmp/uc_media/sample.mp4',
      output: videoOut,
      preset: '720p',
    );
    expect(File(videoOut).lengthSync(), greaterThan(1024));

    final extracted = '/tmp/uc_media/extracted.m4a';
    await MediaService.extractAudio(
      input: '/tmp/uc_media/sample.mp4',
      output: extracted,
    );
    expect(File(extracted).lengthSync(), greaterThan(1024));
  }, skip: !Platform.isMacOS);
}
