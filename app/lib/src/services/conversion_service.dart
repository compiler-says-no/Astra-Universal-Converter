import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:converter_core/converter_core.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

class PickedFile {
  PickedFile({
    required this.name,
    required this.bytes,
    required this.format,
    this.path,
    this.warning,
  });

  final String name;
  final Uint8List bytes;
  final FileFormat format;
  final String? path;

  /// 大文件等非阻断性提示，由界面决定如何展示。
  final String? warning;

  int get size => bytes.length;
}

/// 用户主动取消转换。
class ConversionCancelled implements Exception {
  const ConversionCancelled();

  @override
  String toString() => '转换已取消。';
}

/// 一次可取消、可上报进度的后台转换。
class ConversionJob {
  ConversionJob._(this._isolate, this._port, this._completer);

  final Isolate _isolate;
  final ReceivePort _port;
  final Completer<ConversionResult> _completer;
  var _cancelled = false;

  Future<ConversionResult> get done => _completer.future;

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _isolate.kill(priority: Isolate.immediate);
    _port.close();
    if (!_completer.isCompleted) {
      _completer.completeError(const ConversionCancelled());
    }
  }
}

class ConversionService {
  static const _formatAssets = 'packages/converter_core/assets/fonts';
  static const _channel = MethodChannel('universal_converter/native');

  /// 单文件读取上限：超过后拒绝，避免整包读入内存导致卡死或崩溃。
  static const int maxFileBytes = 300 * 1024 * 1024;

  /// 超过该体积时提示用户可能较慢。
  static const int warnFileBytes = 80 * 1024 * 1024;

  static const List<String> _allowedExtensions = [
    'docx',
    'xlsx',
    'pptx',
    'pdf',
    'txt',
    'md',
    'markdown',
    'html',
    'htm',
    'csv',
    'epub',
    'srt',
    'vtt',
    'ass',
    'png',
    'jpg',
    'jpeg',
    'gif',
    'webp',
    'heic',
    'heif',
    'avif',
  ];

  static Uint8List? _regularFont;
  static Uint8List? _boldFont;

  static bool get isDesktop =>
      Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  /// 选择单个文件（多选时取第一个）。
  static Future<PickedFile?> pickFile() async {
    final files = await pickFiles();
    return files.isEmpty ? null : files.first;
  }

  /// 选择多个文件，按用户选择顺序返回。
  static Future<List<PickedFile>> pickFiles() async {
    final files = await FilePicker.pickFiles(
      dialogTitle: '选择要转换的文件',
      type: FileType.custom,
      allowedExtensions: _allowedExtensions,
    );
    final result = <PickedFile>[];
    for (final file in files) {
      result.add(await _readPickedFile(file));
    }
    return result;
  }

  static Future<PickedFile> _readPickedFile(PlatformFile file) async {
    final size = await file.length() ?? 0;
    if (size > maxFileBytes) {
      throw ConversionException(
        '「${file.name}」约 ${_mb(size)} MB，超过单文件 ${_mb(maxFileBytes)} MB 上限。'
        '请先压缩或拆分后再转换。',
      );
    }
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) {
      throw ConversionException('文件内容为空或无法读取。');
    }
    if (bytes.length > maxFileBytes) {
      throw ConversionException(
        '「${file.name}」超过单文件 ${_mb(maxFileBytes)} MB 上限。'
        '请先压缩或拆分后再转换。',
      );
    }
    final detected = FileFormat.detect(file.name, bytes);
    if (detected == null) {
      throw ConversionException('无法识别「${file.name}」的格式，请检查文件扩展名。');
    }
    return PickedFile(
      name: file.name,
      bytes: bytes,
      format: detected,
      path: file.path,
      warning: _largeFileWarning(bytes.length),
    );
  }

  static Future<PickedFile> loadPath(String path) async {
    final file = File(path);
    final size = await file.length();
    final name = p.basename(path);
    if (size > maxFileBytes) {
      throw ConversionException(
        '「$name」约 ${_mb(size)} MB，超过单文件 ${_mb(maxFileBytes)} MB 上限。'
        '请先压缩或拆分后再转换。',
      );
    }
    final bytes = await file.readAsBytes();
    final format = FileFormat.detect(name, bytes);
    if (format == null) {
      throw ConversionException('无法识别「$name」的格式。');
    }
    return PickedFile(
      name: name,
      bytes: bytes,
      format: format,
      path: path,
      warning: _largeFileWarning(bytes.length),
    );
  }

  static String? _largeFileWarning(int size) {
    if (size <= warnFileBytes) return null;
    return '文件约 ${_mb(size)} MB，转换时占用内存较高，请耐心等待。';
  }

  static String _mb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

  /// 兼容旧调用：等待转换完成。
  static Future<ConversionResult> convert({
    required PickedFile file,
    required FileFormat target,
    PdfPageSize pdfPageSize = PdfPageSize.a4,
    int imageQuality = 88,
    int imageMaxDimension = 0,
  }) async {
    final job = await startConvert(
      file: file,
      target: target,
      pdfPageSize: pdfPageSize,
      imageQuality: imageQuality,
      imageMaxDimension: imageMaxDimension,
    );
    return job.done;
  }

  /// 启动可取消、可上报进度的转换任务。
  static Future<ConversionJob> startConvert({
    required PickedFile file,
    required FileFormat target,
    PdfPageSize pdfPageSize = PdfPageSize.a4,
    int imageQuality = 88,
    int imageMaxDimension = 0,
    void Function(String stage, double fraction)? onProgress,
  }) async {
    var source = file;
    if (file.format == FileFormat.heic || file.format == FileFormat.avif) {
      onProgress?.call('正在解码 ${file.format.label}…', 0.05);
      final decoded = await decodeImageWithNative(file.bytes);
      source = PickedFile(
        name: file.name,
        bytes: decoded,
        format: FileFormat.png,
        path: file.path,
      );
    }

    Uint8List? fontBytes;
    Uint8List? boldBytes;
    if (target == FileFormat.pdf) {
      fontBytes = await _loadFont(regular: true);
      boldBytes = await _loadFont(regular: false);
    }

    final port = ReceivePort();
    final completer = Completer<ConversionResult>();
    final isolate = await Isolate.spawn(_runConvert, {
      'send': port.sendPort,
      'input': source.bytes,
      'source': source.format.name,
      'target': target.name,
      'name': file.name,
      'font': fontBytes,
      'boldFont': boldBytes,
      'pageSize': pdfPageSize.name,
      'quality': imageQuality,
      'maxDimension': imageMaxDimension,
    });

    port.listen((message) {
      if (message is! Map) return;
      switch (message['type']) {
        case 'progress':
          onProgress?.call(
            message['stage'] as String,
            (message['fraction'] as num).toDouble(),
          );
        case 'done':
          if (!completer.isCompleted) {
            completer.complete(
              ConversionResult(
                bytes: message['bytes'] as Uint8List,
                suggestedFileName: message['name'] as String,
                warnings: (message['warnings'] as List).cast<String>(),
              ),
            );
          }
        case 'error':
          if (!completer.isCompleted) {
            completer.completeError(
              ConversionException(message['message'] as String),
            );
          }
      }
    });

    final job = ConversionJob._(isolate, port, completer);
    completer.future.whenComplete(() {
      port.close();
      isolate.kill(priority: Isolate.immediate);
    }).ignore();
    return job;
  }

  static void _runConvert(Map<String, Object?> message) async {
    final send = message['send'] as SendPort;
    try {
      final result = await Converter.convert(
        input: message['input'] as Uint8List,
        source: FileFormat.values.byName(message['source'] as String),
        target: FileFormat.values.byName(message['target'] as String),
        sourceFileName: message['name'] as String,
        pdfFontBytes: message['font'] as Uint8List?,
        pdfBoldFontBytes: message['boldFont'] as Uint8List?,
        options: ConversionOptions(
          pdfPageSize: PdfPageSize.values.byName(message['pageSize'] as String),
          imageQuality: message['quality'] as int,
          imageMaxDimension: message['maxDimension'] as int,
        ),
        onProgress: (stage, fraction) => send.send({
          'type': 'progress',
          'stage': stage,
          'fraction': fraction,
        }),
      );
      send.send({
        'type': 'done',
        'bytes': result.bytes,
        'name': result.suggestedFileName,
        'warnings': result.warnings,
      });
    } on ConversionException catch (error) {
      send.send({'type': 'error', 'message': error.message});
    } catch (error) {
      send.send({'type': 'error', 'message': '$error'});
    }
  }

  // ---------------------------------------------------------------------------
  // 原生图片解码与 PDF 能力（macOS / iOS）
  // ---------------------------------------------------------------------------

  /// 用系统 ImageIO 解码 HEIC/AVIF，返回 PNG 字节。
  static Future<Uint8List> decodeImageWithNative(Uint8List bytes) async {
    if (!Platform.isMacOS) {
      throw ConversionException('HEIC/AVIF 解码当前仅在 macOS 上可用。');
    }
    return _invokeBytes('decodeImage', {'data': bytes}, '系统未能解码这张图片。');
  }

  static Future<Uint8List> compressPdf(Uint8List bytes) =>
      _invokePdf('compressPdf', {'data': bytes});

  static Future<Uint8List> encryptPdf(
    Uint8List bytes, {
    required String userPassword,
    required String ownerPassword,
  }) =>
      _invokePdf('encryptPdf', {
        'data': bytes,
        'userPassword': userPassword,
        'ownerPassword': ownerPassword,
      });

  static Future<Uint8List> decryptPdf(
    Uint8List bytes, {
    required String password,
  }) =>
      _invokePdf('decryptPdf', {'data': bytes, 'password': password});

  /// 渲染 PDF 指定页为 PNG，[width] 为像素宽度。
  static Future<Uint8List> renderPdfPage(
    Uint8List bytes, {
    required int index,
    int width = 640,
  }) =>
      _invokePdf('renderPdfPage', {
        'data': bytes,
        'index': index,
        'width': width,
      });

  /// A3 试卷转 A4：macOS 先用 PDFKit 字符边界寻找不切字的中缝，
  /// 其他平台或分析失败时回退到纯 Dart 几何拆分。
  static Future<Uint8List> convertA3ToA4(Uint8List bytes) async {
    final guides = <int, PdfA4Guide>{};
    if (Platform.isMacOS) {
      try {
        final result = await _channel.invokeMethod<List<Object?>>(
          'pdfA3Guides',
          {'data': bytes},
        );
        if (result != null) {
          for (var index = 0; index < result.length; index++) {
            final item = result[index];
            if (item is! Map) continue;
            final split = item['split'];
            if (split is! num) continue;
            final top = item['top'];
            final bottom = item['bottom'];
            guides[index] = PdfA4Guide(
              split.toDouble(),
              top: top is num ? top.toDouble() : null,
              bottom: bottom is num ? bottom.toDouble() : null,
            );
          }
        }
      } on PlatformException {
        // 原生分析失败不影响基础转换。
      } on MissingPluginException {
        // 非 macOS 或旧构建没有该能力时回退。
      }
    }
    return PdfTools.a3ToA4(bytes, guides: guides);
  }

  static Future<Uint8List> _invokePdf(
    String method,
    Map<String, Object?> args,
  ) async {
    if (!Platform.isMacOS) {
      throw ConversionException('该 PDF 能力当前仅在 macOS 上可用。');
    }
    return _invokeBytes(method, args, '系统未能完成该 PDF 操作。');
  }

  static Future<Uint8List> _invokeBytes(
    String method,
    Map<String, Object?> args,
    String fallback,
  ) async {
    try {
      final result = await _channel.invokeMethod<Uint8List>(method, args);
      if (result == null || result.isEmpty) {
        throw ConversionException(fallback);
      }
      return result;
    } on PlatformException catch (error) {
      throw ConversionException(error.message ?? fallback);
    } on MissingPluginException {
      throw ConversionException('当前平台缺少该原生能力。');
    }
  }

  static Future<Uint8List> _loadFont({required bool regular}) async {
    if (regular && _regularFont != null) return _regularFont!;
    if (!regular && _boldFont != null) return _boldFont!;
    final name = regular
        ? 'LXGWWenKaiLite-Regular.ttf'
        : 'LXGWWenKaiLite-Medium.ttf';
    final data = await rootBundle.load('$_formatAssets/$name');
    final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    if (regular) {
      _regularFont = bytes;
    } else {
      _boldFont = bytes;
    }
    return bytes;
  }

  /// 桌面端弹出保存对话框；移动端保存到应用文档目录。
  static Future<String?> saveResult({
    required Uint8List bytes,
    required String fileName,
  }) async {
    if (isDesktop) {
      final uri = await FilePicker.saveFile(
        dialogTitle: '保存转换结果',
        fileName: fileName,
        bytes: bytes,
        mimeType: _mimeTypeOf(fileName),
      );
      if (uri == null) return null;
      return uri.scheme == 'file' ? uri.toFilePath() : uri.toString();
    }

    final folder = await _documentsFolder();
    final path = _uniquePath(folder.path, fileName);
    await File(path).writeAsBytes(bytes, flush: true);
    return path;
  }

  /// 批量保存：桌面端选择一个目录，移动端写入应用文档目录。
  static Future<({String folder, List<String> paths})?> saveBatch(
    List<({String fileName, Uint8List bytes})> files,
  ) async {
    if (files.isEmpty) return null;
    String folderPath;
    if (isDesktop) {
      final picked = await FilePicker.pickDirectory(
        dialogTitle: '选择保存文件夹',
      );
      if (picked == null || !picked.isScheme('file')) return null;
      folderPath = picked.toFilePath();
    } else {
      folderPath = (await _documentsFolder()).path;
    }
    final paths = <String>[];
    for (final file in files) {
      final path = _uniquePath(folderPath, file.fileName);
      await File(path).writeAsBytes(file.bytes, flush: true);
      paths.add(path);
    }
    return (folder: folderPath, paths: paths);
  }

  static Future<Directory> _documentsFolder() async {
    final documents = await getApplicationDocumentsDirectory();
    final folder = Directory('${documents.path}/Astra Universal Converter');
    if (!folder.existsSync()) folder.createSync(recursive: true);
    return folder;
  }

  static String _uniquePath(String folder, String fileName) {
    var path = '$folder/$fileName';
    var index = 1;
    final extension = p.extension(fileName);
    final stem = p.basenameWithoutExtension(fileName);
    while (File(path).existsSync()) {
      path = '$folder/$stem ($index)$extension';
      index++;
    }
    return path;
  }

  static Future<void> shareFile(
    String path, {
    Rect? origin,
  }) async {
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(path)],
        text: '来自「Astra Universal Converter」的本地转换结果',
        sharePositionOrigin: origin,
      ),
    );
  }

  /// 用系统默认程序打开转换结果。
  static Future<void> openFile(String path) async {
    if (Platform.isMacOS) {
      await Process.run('open', [path]);
    } else if (Platform.isWindows) {
      await Process.run('cmd', ['/c', 'start', '', path]);
    } else if (Platform.isLinux) {
      await Process.run('xdg-open', [path]);
    } else {
      await shareFile(path);
    }
  }

  static Future<void> revealInFolder(String path) async {
    if (Platform.isMacOS) {
      await Process.run('open', ['-R', path]);
    } else if (Platform.isWindows) {
      await Process.run('explorer', ['/select,${path.replaceAll('/', '\\')}']);
    } else if (Platform.isLinux) {
      await Process.run('xdg-open', [File(path).parent.path]);
    }
  }

  static String _mimeTypeOf(String fileName) {
    switch (p.extension(fileName).toLowerCase()) {
      case '.pdf':
        return 'application/pdf';
      case '.docx':
        return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      case '.xlsx':
        return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
      case '.pptx':
        return 'application/vnd.openxmlformats-officedocument.presentationml.presentation';
      case '.csv':
        return 'text/csv';
      case '.html':
        return 'text/html';
      case '.md':
        return 'text/markdown';
      case '.epub':
        return 'application/epub+zip';
      case '.srt':
        return 'application/x-subrip';
      case '.vtt':
        return 'text/vtt';
      case '.ass':
        return 'text/x-ssa';
      case '.png':
        return 'image/png';
      case '.jpg':
      case '.jpeg':
        return 'image/jpeg';
      case '.gif':
        return 'image/gif';
      case '.webp':
        return 'image/webp';
      case '.heic':
        return 'image/heic';
      case '.avif':
        return 'image/avif';
      default:
        return 'text/plain';
    }
  }

  /// 选择多张图片（图片转 PDF 使用），保持用户选择顺序。
  static Future<List<PickedFile>> pickImages() async {
    final files = await FilePicker.pickFiles(
      dialogTitle: '选择图片文件',
      type: FileType.custom,
      allowedExtensions: const [
        'png',
        'jpg',
        'jpeg',
        'gif',
        'webp',
        'heic',
        'heif',
        'avif',
      ],
    );
    final result = <PickedFile>[];
    for (final file in files) {
      result.add(await _readPickedFile(file));
    }
    return result;
  }

  /// 把多张图片按顺序合成一个 PDF；HEIC/AVIF 在 macOS 上先由系统解码。
  static Future<Uint8List> imagesToPdf(
    List<PickedFile> images, {
    PdfPageSize pageSize = PdfPageSize.a4,
    bool fitToPage = true,
  }) async {
    final inputs = <Uint8List>[];
    for (final image in images) {
      if (image.format == FileFormat.heic || image.format == FileFormat.avif) {
        inputs.add(await decodeImageWithNative(image.bytes));
      } else {
        inputs.add(image.bytes);
      }
    }
    try {
      return await ImageToPdf.convert(
        inputs,
        pageSize: pageSize,
        fitToPage: fitToPage,
      );
    } on FormatException catch (error) {
      throw ConversionException(error.message);
    }
  }

  /// 选择多个 PDF（PDF 工具箱使用），保持用户选择顺序。
  static Future<List<PickedFile>> pickPdfs() async {
    final files = await FilePicker.pickFiles(
      dialogTitle: '选择 PDF 文件',
      type: FileType.custom,
      allowedExtensions: const ['pdf'],
    );
    final result = <PickedFile>[];
    for (final file in files) {
      if ((await file.length() ?? 0) > maxFileBytes) {
        throw ConversionException(
          '「${file.name}」超过 ${_mb(maxFileBytes)} MB 上限。',
        );
      }
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) continue;
      result.add(
        PickedFile(
          name: file.name,
          bytes: bytes,
          format: FileFormat.pdf,
          path: file.path,
        ),
      );
    }
    return result;
  }
}
