import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 音视频与 OCR 的本地处理结果。
class MediaFile {
  MediaFile({
    required this.name,
    required this.path,
    required this.size,
    this.duration = 0,
    this.hasVideo = false,
    this.hasAudio = false,
  });

  final String name;
  final String path;
  final int size;
  final double duration;
  final bool hasVideo;
  final bool hasAudio;

  String get extension => p.extension(name).replaceFirst('.', '').toLowerCase();

  bool get isPdf => extension == 'pdf';
}

class OcrResult {
  OcrResult({required this.text, required this.pages});

  final String text;
  final int pages;
}

/// 四平台共用同一通道契约，原生后端与格式选项按实际能力区分。
class MediaService {
  static const _channel = MethodChannel('universal_converter/native');

  static bool get isSupported =>
      Platform.isMacOS ||
      Platform.isWindows ||
      Platform.isAndroid ||
      Platform.isIOS;

  static bool get isMobile => Platform.isAndroid || Platform.isIOS;

  static bool get supportsAudioBitrate =>
      Platform.isMacOS || Platform.isWindows || Platform.isAndroid;

  static String get platformName {
    if (Platform.isMacOS) return 'macOS';
    if (Platform.isWindows) return 'Windows';
    if (Platform.isAndroid) return 'Android';
    if (Platform.isIOS) return 'iOS';
    return '当前平台';
  }

  static String get engineDescription {
    if (Platform.isMacOS) {
      return 'macOS AVFoundation / AudioToolbox / Vision / PDFKit';
    }
    if (Platform.isWindows) {
      return 'Windows MediaTranscoder / Windows OCR / PDF API';
    }
    if (Platform.isAndroid) return 'AndroidX Media3 / 离线 ML Kit / PdfRenderer';
    if (Platform.isIOS) return 'iOS AVFoundation / Vision / PDFKit';
    return '系统原生能力';
  }

  static List<String> get audioInputExtensions {
    if (Platform.isAndroid) {
      return const ['mp3', 'm4a', 'aac', 'wav', 'flac', 'ogg', 'amr'];
    }
    if (Platform.isWindows) {
      return const ['mp3', 'm4a', 'aac', 'wav', 'flac', 'wma'];
    }
    return const [
      'mp3',
      'm4a',
      'aac',
      'wav',
      'aiff',
      'aif',
      'caf',
      'flac',
      'alac',
    ];
  }

  static List<String> get videoInputExtensions {
    if (Platform.isAndroid) return const ['mp4', 'm4v', '3gp'];
    if (Platform.isWindows) return const ['mp4', 'm4v'];
    return const ['mp4', 'mov', 'm4v'];
  }

  static List<String> get ocrInputExtensions {
    if (Platform.isAndroid) {
      return const ['pdf', 'png', 'jpg', 'jpeg', 'bmp', 'gif', 'webp'];
    }
    if (Platform.isWindows) {
      return const ['pdf', 'png', 'jpg', 'jpeg', 'tif', 'tiff', 'bmp', 'gif'];
    }
    return const [
      'pdf',
      'png',
      'jpg',
      'jpeg',
      'heic',
      'heif',
      'tif',
      'tiff',
      'bmp',
      'gif',
      'webp',
    ];
  }

  static List<String> get audioOutputFormats {
    if (Platform.isAndroid || Platform.isIOS) return const ['m4a'];
    if (Platform.isWindows) return const ['m4a', 'wav'];
    return const ['m4a', 'alac', 'wav', 'aiff', 'caf'];
  }

  static List<String> get videoContainers {
    if (Platform.isMacOS || Platform.isIOS) return const ['mp4', 'mov'];
    return const ['mp4'];
  }

  static List<String> get videoPresets {
    if (Platform.isWindows) return const ['highest', '1080p', '720p'];
    return const ['highest', '1080p', '720p', '540p'];
  }

  static String get formatNote {
    if (Platform.isAndroid) {
      return '音频输出 M4A（AAC）；视频输出 MP4（H.264/AAC），支持最高质量、1080p、720p、540p。'
          '源文件能否处理取决于设备解码器；MKV、AVI、WebM 等不在选择范围内。';
    }
    if (Platform.isIOS) {
      return '音频输出 M4A（AAC）；视频输出 MP4 / MOV，支持最高质量、1080p、720p、540p。'
          '源文件编码必须受 iOS 系统支持。';
    }
    if (Platform.isWindows) {
      return '音频输出 M4A（AAC）/ WAV；视频输出 MP4，支持自动质量、1080p、720p。'
          '源文件能否处理取决于 Windows 已安装的编解码器。';
    }
    return '音频输出 M4A（AAC）、ALAC、WAV、AIFF、CAF；视频输出 MP4 / MOV。'
        'MKV、AVI、WebM 等容器会在选择时过滤，避免假支持。';
  }

  static String get ocrNote {
    if (Platform.isAndroid) {
      return '识别使用随应用打包的 ML Kit 中文与英文模型，无需联网下载；PDF 由系统逐页渲染。'
          '手写体、艺术字、严重倾斜或低分辨率图片的准确率会下降。';
    }
    if (Platform.isWindows) {
      return '识别使用 Windows OCR，PDF 由系统逐页渲染。自动模式优先中文模型；'
          '若提示缺少语言，请先在 Windows 设置中安装对应 OCR 语言包。';
    }
    return '识别使用 $platformName Vision 文字识别，支持简体中文与英文混排；'
        '手写体、艺术字、严重倾斜或低分辨率图片的准确率会下降。';
  }

  static void _ensureSupported() {
    if (!isSupported) {
      throw MediaException('音视频转换与 OCR 未在当前平台提供。');
    }
  }

  static Future<MediaFile?> pickAudio() =>
      _pick(title: '选择音频文件', extensions: audioInputExtensions);

  static Future<MediaFile?> pickVideo() =>
      _pick(title: '选择视频文件', extensions: videoInputExtensions);

  static Future<MediaFile?> pickOcrInput() =>
      _pick(title: '选择图片或 PDF', extensions: ocrInputExtensions);

  static Future<MediaFile?> _pick({
    required String title,
    required List<String> extensions,
  }) async {
    _ensureSupported();
    final file = await FilePicker.pickFile(
      dialogTitle: title,
      type: FileType.custom,
      allowedExtensions: extensions,
    );
    if (file == null) return null;
    final path = file.path;
    if (path == null || path.isEmpty) {
      throw MediaException('无法读取所选文件的路径，请重新选择。');
    }
    return describe(path);
  }

  /// 读取文件基本信息，不把大文件读入内存。
  static Future<MediaFile> describe(String path) async {
    final name = p.basename(path);
    final size = await File(path).length();
    var duration = 0.0;
    var hasVideo = false;
    var hasAudio = false;
    if (isSupported) {
      try {
        final info = await _channel.invokeMapMethod<String, dynamic>(
          'probeMedia',
          {'path': path},
        );
        duration = (info?['duration'] as num?)?.toDouble() ?? 0;
        hasVideo = info?['hasVideo'] as bool? ?? false;
        hasAudio = info?['hasAudio'] as bool? ?? false;
      } on PlatformException {
        // 探测失败不影响后续转换，界面只显示大小。
      }
    }
    return MediaFile(
      name: name,
      path: path,
      size: size,
      duration: duration,
      hasVideo: hasVideo,
      hasAudio: hasAudio,
    );
  }

  static Future<String?> chooseSavePath(String fileName) async {
    _ensureSupported();
    if (isMobile) {
      final documents = await getApplicationDocumentsDirectory();
      final folder = Directory('${documents.path}/Astra Universal Converter');
      if (!folder.existsSync()) folder.createSync(recursive: true);
      var path = '${folder.path}/$fileName';
      var index = 1;
      final extension = p.extension(fileName);
      final stem = p.basenameWithoutExtension(fileName);
      while (File(path).existsSync()) {
        path = '${folder.path}/$stem ($index)$extension';
        index++;
      }
      return path;
    }
    try {
      return await _channel.invokeMethod<String>('chooseSavePath', {
        'fileName': fileName,
      });
    } on PlatformException catch (error) {
      throw MediaException(error.message ?? '无法选择保存位置。');
    }
  }

  static Future<OcrResult> ocr({
    required String path,
    required String language,
  }) async {
    _ensureSupported();
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>('ocr', {
        'path': path,
        'language': language,
      });
      final text = (result?['text'] as String?)?.trim() ?? '';
      final pages = (result?['pages'] as num?)?.toInt() ?? 1;
      return OcrResult(text: text, pages: pages);
    } on PlatformException catch (error) {
      throw MediaException(error.message ?? '文字识别失败。');
    }
  }

  static Future<String> convertAudio({
    required String input,
    required String output,
    required String format,
    required int bitrate,
  }) async {
    _ensureSupported();
    try {
      final path = await _channel.invokeMethod<String>('convertAudio', {
        'input': input,
        'output': output,
        'format': format,
        'bitrate': bitrate,
      });
      return path ?? output;
    } on PlatformException catch (error) {
      throw MediaException(error.message ?? '音频转换失败。');
    }
  }

  static Future<String> convertVideo({
    required String input,
    required String output,
    required String preset,
  }) async {
    _ensureSupported();
    try {
      final path = await _channel.invokeMethod<String>('convertVideo', {
        'input': input,
        'output': output,
        'preset': preset,
      });
      return path ?? output;
    } on PlatformException catch (error) {
      throw MediaException(error.message ?? '视频转换失败。');
    }
  }

  static Future<String> extractAudio({
    required String input,
    required String output,
  }) async {
    _ensureSupported();
    try {
      final path = await _channel.invokeMethod<String>('extractAudio', {
        'input': input,
        'output': output,
      });
      return path ?? output;
    } on PlatformException catch (error) {
      throw MediaException(error.message ?? '提取音频失败。');
    }
  }
}

class MediaException implements Exception {
  MediaException(this.message);

  final String message;

  @override
  String toString() => message;
}
