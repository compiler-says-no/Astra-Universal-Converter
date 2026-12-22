import 'dart:async';
import 'dart:convert';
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

/// 独立浮窗几何信息（屏幕坐标，左上角原点、y 向下，逻辑像素）。
class FloatingWindowGeometry {
  const FloatingWindowGeometry({required this.window, required this.screen});

  /// 浮窗当前窗口矩形。
  final Rect window;

  /// 浮窗所在屏幕的可视区域（不含菜单栏 / Dock）。
  final Rect screen;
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

  ConversionJob.completed(ConversionResult result)
      : _isolate = null,
        _port = null,
        _completer = Completer<ConversionResult>()..complete(result);

  final Isolate? _isolate;
  final ReceivePort? _port;
  final Completer<ConversionResult> _completer;
  var _cancelled = false;

  Future<ConversionResult> get done => _completer.future;

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _isolate?.kill(priority: Isolate.immediate);
    _port?.close();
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
    'json',
    'yaml',
    'yml',
    'toml',
    'xml',
    'geojson',
    'kml',
    'gpx',
    'stl',
    'obj',
    'glb',
    'zip',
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
    bool imageGrayscale = false,
    ImageCrop? imageCrop,
  }) async {
    final job = await startConvert(
      file: file,
      target: target,
      pdfPageSize: pdfPageSize,
      imageQuality: imageQuality,
      imageMaxDimension: imageMaxDimension,
      imageGrayscale: imageGrayscale,
      imageCrop: imageCrop,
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
    bool imageGrayscale = false,
    ImageCrop? imageCrop,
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

    // PDF → 图片需要系统渲染器（PDFKit / PdfRenderer / Windows.Data.Pdf）。
    if (source.format == FileFormat.pdf &&
        (target == FileFormat.png || target == FileFormat.jpg)) {
      final result = await _pdfToImages(
        source,
        target,
        quality: imageQuality,
        width: imageMaxDimension > 0 ? imageMaxDimension : 1600,
        onProgress: onProgress,
      );
      return ConversionJob.completed(result);
    }

    // 图片型/扫描件 PDF 没有文字层，纯文本提取会失败；
    // 转文档类格式时改用系统本地 OCR 识别文字兜底（不联网）。
    if (source.format == FileFormat.pdf &&
        target != FileFormat.zip &&
        target != FileFormat.png &&
        target != FileFormat.jpg) {
      final hasText = await _pdfHasTextLayer(source.bytes);
      if (!hasText) {
        return ConversionJob.completed(
          await _convertScannedPdf(
            source: source,
            target: target,
            onProgress: onProgress,
          ),
        );
      }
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
      'grayscale': imageGrayscale,
      'crop': imageCrop?.toJson(),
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

  /// PDF 是否带有可提取的文字层；解析异常时返回 true，交给正常流程报错。
  static Future<bool> _pdfHasTextLayer(Uint8List bytes) async {
    try {
      return await Isolate.run(() {
        return PdfTextExtractor.extract(bytes).trim().isNotEmpty;
      });
    } catch (_) {
      return true;
    }
  }

  /// 没有文字层的 PDF：用系统 OCR（Vision / Windows OCR / ML Kit）识别后，
  /// 以识别出的文本为源继续转换成目标格式。
  static Future<ConversionResult> _convertScannedPdf({
    required PickedFile source,
    required FileFormat target,
    void Function(String stage, double fraction)? onProgress,
  }) async {
    onProgress?.call('PDF 没有文字层，正在本地识别文字…', 0.15);
    final text = await _ocrPdfText(source.bytes);
    if (text.trim().isEmpty) {
      throw ConversionException(
        '没有从 PDF 中识别到文字。它可能是模糊的扫描件、纯图片或受保护的文档；'
        '请先确认页面清晰可读，或到「音视频 / OCR」页手动识别。',
      );
    }
    final stem = p.basenameWithoutExtension(source.name);
    const notice = 'PDF 没有文字层，已用系统 OCR 在本地识别文字（可能有少量识别误差），不保留版面。';
    if (target == FileFormat.txt) {
      onProgress?.call('完成', 1);
      return ConversionResult(
        bytes: Uint8List.fromList(utf8.encode(text)),
        suggestedFileName: '$stem.txt',
        warnings: const [notice],
      );
    }
    onProgress?.call('正在转换为${target.label}…', 0.7);
    final result = await Converter.convert(
      input: Uint8List.fromList(utf8.encode(text)),
      source: FileFormat.txt,
      target: target,
      sourceFileName: '$stem.txt',
    );
    onProgress?.call('完成', 1);
    return ConversionResult(
      bytes: result.bytes,
      suggestedFileName: result.suggestedFileName,
      warnings: [notice, ...result.warnings],
    );
  }

  static Future<String> _ocrPdfText(Uint8List bytes) async {
    if (!Platform.isMacOS &&
        !Platform.isWindows &&
        !Platform.isAndroid &&
        !Platform.isIOS) {
      throw ConversionException('PDF 没有文字层，且当前平台缺少本地 OCR 能力。');
    }
    final dir = await getTemporaryDirectory();
    final file = File(
      p.join(dir.path, 'astra_ocr_${DateTime.now().microsecondsSinceEpoch}.pdf'),
    );
    await file.writeAsBytes(bytes, flush: true);
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>('ocr', {
        'path': file.path,
        'language': 'auto',
      });
      return (result?['text'] as String? ?? '').trim();
    } on PlatformException catch (error) {
      throw ConversionException(error.message ?? '本地 OCR 识别失败。');
    } on MissingPluginException {
      throw ConversionException('当前平台缺少该原生能力。');
    } finally {
      try {
        if (file.existsSync()) file.deleteSync();
      } catch (_) {}
    }
  }

  static void _runConvert(Map<String, Object?> message) async {
    final send = message['send'] as SendPort;
    try {
      final cropJson = message['crop'];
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
          imageGrayscale: message['grayscale'] as bool? ?? false,
          imageCrop: cropJson == null ? null : ImageCrop.fromJson(cropJson),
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

  /// 把 PDF 逐页渲染为 PNG / JPG；多页结果打包为 ZIP。
  static Future<ConversionResult> pdfToImages(
    PickedFile file, {
    FileFormat target = FileFormat.png,
    int width = 1600,
    int quality = 90,
    void Function(String stage, double fraction)? onProgress,
  }) {
    return _pdfToImages(
      file,
      target,
      quality: quality,
      width: width,
      onProgress: onProgress,
    );
  }

  static Future<ConversionResult> _pdfToImages(
    PickedFile file,
    FileFormat target, {
    required int quality,
    required int width,
    void Function(String stage, double fraction)? onProgress,
  }) async {
    final int count;
    try {
      count = PdfTools.pageCount(file.bytes);
    } on PdfToolException catch (error) {
      throw ConversionException(error.message);
    }
    if (count <= 0) {
      throw ConversionException('这个 PDF 没有可渲染的页面。');
    }
    final stem = p.basenameWithoutExtension(file.name);
    final images = <Uint8List>[];
    for (var index = 0; index < count; index++) {
      onProgress?.call('正在渲染第 ${index + 1}/$count 页…', (index + 1) / (count + 1));
      final png = await renderPdfPage(file.bytes, index: index, width: width);
      images.add(
        target == FileFormat.jpg
            ? ImageConverter.convert(png, FileFormat.jpg, quality: quality)
            : png,
      );
    }
    onProgress?.call('正在生成结果…', 0.95);
    if (images.length == 1) {
      return ConversionResult(
        bytes: images.first,
        suggestedFileName: '$stem.${target.extension}',
        warnings: const ['PDF 页面已按系统渲染器栅格化，文字不可再选中。'],
      );
    }
    final zip = ZipTools.pack([
      for (var index = 0; index < images.length; index++)
        (
          name: '$stem-第${index + 1}页.${target.extension}',
          bytes: images[index],
        ),
    ]);
    return ConversionResult(
      bytes: zip,
      suggestedFileName: '$stem-图片.zip',
      warnings: [
        'PDF 共 $count 页，已逐页导出为图片并打包成 ZIP；图片已栅格化，文字不可再选中。',
      ],
    );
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
  /// 支持 macOS / iOS / Android / Windows 的系统 PDF 渲染器。
  static Future<Uint8List> renderPdfPage(
    Uint8List bytes, {
    required int index,
    int width = 640,
  }) {
    if (!Platform.isMacOS &&
        !Platform.isIOS &&
        !Platform.isAndroid &&
        !Platform.isWindows) {
      throw ConversionException('PDF 页面渲染当前不支持当前平台。');
    }
    return _invokeBytes(
      'renderPdfPage',
      {'data': bytes, 'index': index, 'width': width},
      '系统未能渲染该 PDF 页面。',
    );
  }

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

  /// 桌面端默认保存到源文件旁；[saveAs] 为 true 时弹出保存对话框。
  /// 移动端保存到应用文档目录。
  static Future<String?> saveResult({
    required Uint8List bytes,
    required String fileName,
    String? sourcePath,
    bool saveAs = false,
  }) async {
    if (isDesktop) {
      if (!saveAs && sourcePath != null && sourcePath.isNotEmpty) {
        final folder = p.dirname(sourcePath);
        if (Directory(folder).existsSync()) {
          final path = _uniquePath(folder, fileName);
          await File(path).writeAsBytes(bytes, flush: true);
          return path;
        }
      }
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

  /// 批量保存：桌面端默认各自保存到源文件旁；任一文件缺少源路径时改为选择目录。
  /// 移动端写入应用文档目录。
  static Future<({String folder, List<String> paths})?> saveBatch(
    List<({String fileName, Uint8List bytes, String? sourcePath})> files, {
    bool saveAs = false,
  }) async {
    if (files.isEmpty) return null;
    final paths = <String>[];
    if (isDesktop &&
        !saveAs &&
        files.every(
          (file) =>
              file.sourcePath != null &&
              file.sourcePath!.isNotEmpty &&
              Directory(p.dirname(file.sourcePath!)).existsSync(),
        )) {
      String? folder;
      for (final file in files) {
        final dir = p.dirname(file.sourcePath!);
        folder ??= dir;
        final path = _uniquePath(dir, file.fileName);
        await File(path).writeAsBytes(file.bytes, flush: true);
        paths.add(path);
      }
      return (folder: folder!, paths: paths);
    }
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
    for (final file in files) {
      final path = _uniquePath(folderPath, file.fileName);
      await File(path).writeAsBytes(file.bytes, flush: true);
      paths.add(path);
    }
    return (folder: folderPath, paths: paths);
  }

  /// 选择文件夹（监控文件夹、ZIP 解压使用）。
  static Future<String?> pickFolder({String title = '选择文件夹'}) async {
    final picked = await FilePicker.pickDirectory(dialogTitle: title);
    if (picked == null || !picked.isScheme('file')) return null;
    return picked.toFilePath();
  }

  /// 移动端应用文档目录下的默认文件夹。
  static Future<String> documentsFolderPath() async =>
      (await _documentsFolder()).path;

  /// 用其他应用打开（移动端与桌面端均走系统分享/应用选择面板）。
  static Future<void> openWithOtherApp(String path) async {
    try {
      await shareFile(path);
    } catch (_) {
      await openFile(path);
    }
  }

  /// 桌面端鼠标位置（相对应用窗口的逻辑坐标），用于把快捷转换菜单定位到光标处。
  static Future<Offset?> cursorPosition() async {
    if (!Platform.isMacOS && !Platform.isWindows) return null;
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>('cursorPosition');
      final x = (result?['x'] as num?)?.toDouble();
      final y = (result?['y'] as num?)?.toDouble();
      if (x == null || y == null) return null;
      return Offset(x, y);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// 读取系统“用 Astra 打开/分享”传入的文件路径（移动端）。
  static Future<List<String>> consumeSharedFiles() async {
    if (!Platform.isAndroid && !Platform.isIOS && !Platform.isMacOS) {
      return const [];
    }
    try {
      final result = await _channel.invokeListMethod<String>('consumeSharedFiles');
      return result ?? const [];
    } on PlatformException {
      return const [];
    } on MissingPluginException {
      return const [];
    }
  }

  static void Function(List<String> paths)? _sharedFilesCallback;
  static void Function()? _hotkeyCallback;
  static bool _nativeHandlerInstalled = false;

  static void _ensureNativeHandler() {
    if (_nativeHandlerInstalled) return;
    _nativeHandlerInstalled = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'sharedFiles') {
        final args = call.arguments;
        if (args is List) {
          _sharedFilesCallback?.call(args.whereType<String>().toList());
        }
        return null;
      }
      if (call.method == 'globalHotkey') {
        _hotkeyCallback?.call();
        return true;
      }
      return null;
    });
  }

  /// 注册系统分享/打开回调（Android / iOS）。
  static void registerSharedFilesHandler(void Function(List<String> paths) onFiles) {
    _ensureNativeHandler();
    _sharedFilesCallback = onFiles;
  }

  /// 唤醒/唤起独立浮窗（桌面端原生：显示并置顶独立浮窗窗口）。
  static Future<bool> revealFloatingWindow() async {
    if (!Platform.isMacOS && !Platform.isWindows) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('revealFloatingWindow');
      return ok ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 注册全局快捷键回调（macOS / Windows）。
  static void registerHotkeyHandler(void Function() onHotkey) {
    _ensureNativeHandler();
    _hotkeyCallback = onHotkey;
  }

  /// 注册全局快捷键（macOS: ⌘⇧O，Windows: Ctrl+Shift+O）。
  static Future<bool> registerGlobalHotkey() async {
    if (!Platform.isMacOS && !Platform.isWindows) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('registerGlobalHotkey', {
        'shortcut': 'quickConvert',
      });
      return ok ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<void> unregisterGlobalHotkey() async {
    if (!Platform.isMacOS && !Platform.isWindows) return;
    try {
      await _channel.invokeMethod<void>('unregisterGlobalHotkey');
    } catch (_) {
      // 忽略。
    }
  }

  /// 桌面端：把独立浮窗切到置顶常驻层级（独立浮窗 isolate 调用）。
  static Future<bool> setFloatingMode(bool active) async {
    if (!Platform.isMacOS && !Platform.isWindows) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('setFloatingMode', {
        'active': active,
      });
      return ok ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 独立浮窗的几何信息：窗口与所在屏幕可视区域（屏幕坐标，左上角原点、y 向下）。
  static Future<FloatingWindowGeometry?> floatingWindowGeometry() async {
    if (!Platform.isMacOS && !Platform.isWindows) return null;
    try {
      final map =
          await _channel.invokeMapMethod<String, dynamic>('floatingWindowGeometry');
      if (map == null) return null;
      Rect? read(Object? raw) {
        if (raw is! Map) return null;
        double? numOf(Object? v) => (v is num) ? v.toDouble() : null;
        final x = numOf(raw['x']);
        final y = numOf(raw['y']);
        final w = numOf(raw['width']);
        final h = numOf(raw['height']);
        if (x == null || y == null || w == null || h == null) return null;
        return Rect.fromLTWH(x, y, w, h);
      }

      final frame = read(map['window']);
      final screen = read(map['screen']);
      if (frame == null || screen == null) return null;
      return FloatingWindowGeometry(window: frame, screen: screen);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// 桌面端：设置独立浮窗窗口的屏幕位置与大小（屏幕坐标，左上角原点）。
  ///
  /// [regions] 为可选的窗口可见区域（窗口内本地逻辑坐标，每项含
  /// x / y / width / height / radius）；Windows 原生据此裁剪窗口
  /// （圆点圆形、面板圆角矩形），区域外透明且点击穿透；macOS 忽略该项。
  static Future<bool> setFloatingWindowFrame(
    Rect frame, {
    List<Map<String, double>>? regions,
  }) async {
    if (!Platform.isMacOS && !Platform.isWindows) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('setFloatingWindowFrame', {
        'x': frame.left,
        'y': frame.top,
        'width': frame.width,
        'height': frame.height,
        'regions': ?regions,
      });
      return ok ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 桌面端：记录拖动起点（原生随后跟随鼠标移动整个浮窗）。
  static Future<void> beginFloatingDrag() async {
    if (!Platform.isMacOS && !Platform.isWindows) return;
    try {
      await _channel.invokeMethod<void>('beginFloatingDrag');
    } catch (_) {}
  }

  /// 桌面端：跟随鼠标位置移动浮窗，返回相对拖动起点的位移距离。
  static Future<double> updateFloatingDrag() async {
    if (!Platform.isMacOS && !Platform.isWindows) return 0;
    try {
      final moved = await _channel.invokeMethod<num>('updateFloatingDrag');
      return moved?.toDouble() ?? 0;
    } on PlatformException {
      return 0;
    } on MissingPluginException {
      return 0;
    }
  }

  /// 桌面端：结束拖动。
  static Future<void> endFloatingDrag() async {
    if (!Platform.isMacOS && !Platform.isWindows) return;
    try {
      await _channel.invokeMethod<void>('endFloatingDrag');
    } catch (_) {}
  }

  /// 桌面端：从浮窗把主窗口唤回前台（独立浮窗 isolate 调用）。
  static Future<bool> revealMainWindow() async {
    if (!Platform.isMacOS && !Platform.isWindows) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('revealMainWindow');
      return ok ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 桌面端：隐藏主窗口（独立浮窗 isolate 调用），保留浮窗常驻。
  static Future<bool> hideMainWindow() async {
    if (!Platform.isMacOS && !Platform.isWindows) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('hideMainWindow');
      return ok ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 桌面端：退出整个应用（含浮窗）。
  static Future<void> quitApplication() async {
    if (!Platform.isMacOS && !Platform.isWindows) return;
    try {
      await _channel.invokeMethod<void>('quitApplication');
    } catch (_) {}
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
      case '.json':
      case '.geojson':
        return 'application/json';
      case '.yaml':
      case '.yml':
        return 'application/yaml';
      case '.toml':
        return 'application/toml';
      case '.xml':
      case '.kml':
        return 'application/xml';
      case '.gpx':
        return 'application/gpx+xml';
      case '.stl':
        return 'model/stl';
      case '.obj':
        return 'model/obj';
      case '.glb':
        return 'model/gltf-binary';
      case '.zip':
        return 'application/zip';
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
