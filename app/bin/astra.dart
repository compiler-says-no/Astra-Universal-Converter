import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:converter_core/converter_core.dart';
import 'package:path/path.dart' as p;

/// Astra 命令行转换工具，复用与 App 相同的纯 Dart 内核。
///
/// 用法：
///   dart run bin/astra.dart formats
///   dart run bin/astra.dart convert input.docx --to pdf
///   dart run bin/astra.dart batch ./files --to png --out ./out
///   dart run bin/astra.dart extract archive.zip --out ./out
Future<void> main(List<String> args) async {
  if (args.isEmpty || args.first == '--help' || args.first == '-h') {
    _usage();
    return;
  }
  final command = args.first;
  final rest = args.sublist(1);
  try {
    switch (command) {
      case 'formats':
        _formats();
      case 'convert':
        await _convert(rest);
      case 'batch':
        await _batch(rest);
      case 'extract':
        await _extract(rest);
      default:
        stderr.writeln('未知命令：$command');
        _usage();
        exitCode = 64;
    }
  } on FormatException catch (error) {
    stderr.writeln('错误：${error.message}');
    exitCode = 1;
  } on ConversionException catch (error) {
    stderr.writeln('错误：${error.message}');
    exitCode = 1;
  } catch (error) {
    stderr.writeln('错误：$error');
    exitCode = 1;
  }
}

void _usage() {
  stdout.writeln('''
Astra Universal Converter CLI

用法：
  astra formats
  astra convert <输入文件> --to <扩展名> [选项]
  astra batch <目录或文件...> --to <扩展名> [--out <输出目录>] [选项]
  astra extract <ZIP 文件> [--out <输出目录>]

选项：
  --to <ext>            目标格式，例如 pdf / docx / json / png / zip
  -o, --out <路径>      输出文件或目录；convert 默认保存到源文件旁
  --quality <1-100>     图片质量（JPEG / WebP），默认 88
  --max-dim <像素>      图片长边上限，0 为原始尺寸
  --grayscale           图片转灰度
  --crop l,t,r,b        图片裁剪，0–1 归一化比例，例如 0,0,0.5,1
  --page-size a4|letter PDF 页面尺寸
  --recursive            batch 时递归子目录

说明：
  - 全程本地转换，不联网；PDF 转图片需系统渲染器，请在应用内使用。
  - HEIC / AVIF 输入需要系统解码，请在应用内使用。
''');
}

void _formats() {
  stdout.writeln('支持的输入格式与目标格式：');
  for (final format in FileFormat.values) {
    final targets = format == FileFormat.pdf
        ? [FileFormat.png, FileFormat.jpg, ...format.supportedTargets]
        : format.supportedTargets;
    stdout.writeln(
      '  ${format.extension.padRight(8)} ${format.label}  →  '
      '${targets.isEmpty ? '（仅解压/无转换）' : targets.map((t) => t.extension).join(', ')}',
    );
  }
}


(List<String>, List<String>) _splitArgs(List<String> args) {
  const valueOptions = {
    '--to',
    '-o',
    '--out',
    '--quality',
    '--max-dim',
    '--crop',
    '--page-size',
  };
  final positional = <String>[];
  final options = <String>[];
  var i = 0;
  while (i < args.length) {
    final arg = args[i];
    if (valueOptions.contains(arg)) {
      options.add(arg);
      if (i + 1 < args.length) options.add(args[++i]);
      i++;
    } else if (arg.startsWith('-')) {
      options.add(arg);
      i++;
    } else {
      positional.add(arg);
      i++;
    }
  }
  return (positional, options);
}

class _Options {
  FileFormat? target;
  String? out;
  int quality = 88;
  int maxDimension = 0;
  bool grayscale = false;
  ImageCrop? crop;
  PdfPageSize pageSize = PdfPageSize.a4;
  bool recursive = false;
}

_Options _parseOptions(List<String> args) {
  final options = _Options();
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    String next() {
      if (i + 1 >= args.length) {
        throw FormatException('选项 $arg 缺少参数值。');
      }
      return args[++i];
    }

    switch (arg) {
      case '--to':
        final format = FileFormat.fromExtension(next());
        if (format == null) throw FormatException('未知目标格式。');
        options.target = format;
      case '-o':
      case '--out':
        options.out = next();
      case '--quality':
        options.quality = int.tryParse(next())?.clamp(1, 100) ??
            (throw FormatException('--quality 需要 1–100 的整数。'));
      case '--max-dim':
        options.maxDimension = int.tryParse(next())?.clamp(0, 16384) ??
            (throw FormatException('--max-dim 需要非负整数。'));
      case '--grayscale':
        options.grayscale = true;
      case '--crop':
        final parts = next().split(',').map((e) => double.tryParse(e.trim())).toList();
        if (parts.length != 4 || parts.any((e) => e == null)) {
          throw FormatException('--crop 需要 4 个 0–1 数字，例如 0,0,0.5,1。');
        }
        options.crop = ImageCrop(
          left: parts[0]!,
          top: parts[1]!,
          right: parts[2]!,
          bottom: parts[3]!,
        ).normalized();
      case '--page-size':
        final value = next().toLowerCase();
        options.pageSize = switch (value) {
          'a4' => PdfPageSize.a4,
          'letter' => PdfPageSize.letter,
          _ => throw FormatException('--page-size 仅支持 a4 或 letter。'),
        };
      case '--recursive':
        options.recursive = true;
      default:
        throw FormatException('未知选项：$arg');
    }
  }
  return options;
}

Future<ConversionResult> _convertBytes(
  Uint8List bytes,
  FileFormat source,
  FileFormat target,
  String name,
  _Options options,
) async {
  if (source == FileFormat.heic || source == FileFormat.avif) {
    throw ConversionException('HEIC / AVIF 输入需要系统解码，请在应用内转换。');
  }
  if (source == FileFormat.pdf &&
      (target == FileFormat.png || target == FileFormat.jpg)) {
    throw ConversionException('PDF 转图片需要系统渲染器，请在应用内使用。');
  }
  Uint8List? font;
  Uint8List? bold;
  if (target == FileFormat.pdf) {
    font = _findFont('LXGWWenKaiLite-Regular.ttf');
    bold = _findFont('LXGWWenKaiLite-Medium.ttf');
  }
  return Converter.convert(
    input: bytes,
    source: source,
    target: target,
    sourceFileName: name,
    pdfFontBytes: font,
    pdfBoldFontBytes: bold,
    options: ConversionOptions(
      pdfPageSize: options.pageSize,
      imageQuality: options.quality,
      imageMaxDimension: options.maxDimension,
      imageGrayscale: options.grayscale,
      imageCrop: options.crop,
    ),
  );
}

Uint8List? _findFont(String fileName) {
  var dir = Directory.current.absolute;
  for (var i = 0; i < 6; i++) {
    final candidate = File(
      p.join(dir.path, 'packages', 'converter_core', 'assets', 'fonts', fileName),
    );
    if (candidate.existsSync()) return candidate.readAsBytesSync();
    final appCandidate = File(
      p.join(dir.path, 'assets', 'fonts', fileName),
    );
    if (appCandidate.existsSync()) return appCandidate.readAsBytesSync();
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  return null;
}

Future<void> _convert(List<String> args) async {
  final (positional, optionArgs) = _splitArgs(args);
  if (positional.length != 1) {
    throw FormatException('用法：astra convert <输入文件> --to <扩展名>');
  }
  final options = _parseOptions(optionArgs);
  if (options.target == null) {
    throw FormatException('缺少 --to <目标格式>。');
  }
  final inputPath = positional.first;
  final file = File(inputPath);
  if (!file.existsSync()) {
    throw FormatException('输入文件不存在：$inputPath');
  }
  final name = p.basename(inputPath);
  final source = FileFormat.fromExtension(name);
  if (source == null) {
    throw FormatException('无法识别输入格式：$name');
  }
  final target = options.target!;
  if (source == target) {
    throw ConversionException('源格式与目标格式相同。');
  }
  if (!(supportedTargetsOf[source]?.contains(target) ?? false) &&
      !(source == FileFormat.pdf &&
          (target == FileFormat.png || target == FileFormat.jpg))) {
    throw ConversionException('不支持 ${source.label} → ${target.label} 的转换。');
  }
  final bytes = file.readAsBytesSync();
  final result = await _convertBytes(bytes, source, target, name, options);

  final String outputPath;
  if (options.out == null) {
    outputPath = _uniquePath(file.parent.path, result.suggestedFileName);
  } else if (Directory(options.out!).existsSync() ||
      options.out!.endsWith(Platform.pathSeparator)) {
    outputPath = _uniquePath(options.out!, result.suggestedFileName);
  } else {
    outputPath = options.out!;
  }
  await File(outputPath).writeAsBytes(result.bytes, flush: true);
  stdout.writeln('已转换：$inputPath → $outputPath');
  for (final warning in result.warnings) {
    stdout.writeln('  提示：$warning');
  }
}

Future<void> _batch(List<String> args) async {
  final (positional, optionArgs) = _splitArgs(args);
  if (positional.isEmpty) {
    throw FormatException('用法：astra batch <目录或文件...> --to <扩展名> [--out <输出目录>]');
  }
  final options = _parseOptions(optionArgs);
  if (options.target == null) {
    throw FormatException('缺少 --to <目标格式>。');
  }
  final target = options.target!;
  final files = <File>[];
  for (final path in positional) {
    final entity = FileSystemEntity.typeSync(path);
    if (entity == FileSystemEntityType.directory) {
      final dir = Directory(path);
      await for (final item in dir.list(
        recursive: options.recursive,
        followLinks: false,
      )) {
        if (item is File) files.add(item);
      }
    } else if (entity == FileSystemEntityType.file) {
      files.add(File(path));
    } else {
      stderr.writeln('跳过不存在的路径：$path');
    }
  }
  final outputDir = options.out ?? p.join(Directory.current.path, 'astra-output');
  await Directory(outputDir).create(recursive: true);

  var ok = 0;
  var skipped = 0;
  var failed = 0;
  for (final file in files) {
    final name = p.basename(file.path);
    if (name.startsWith('.')) continue;
    final source = FileFormat.fromExtension(name);
    if (source == null || source == target) {
      skipped++;
      continue;
    }
    if (!(supportedTargetsOf[source]?.contains(target) ?? false) &&
        !(source == FileFormat.pdf &&
            (target == FileFormat.png || target == FileFormat.jpg))) {
      skipped++;
      continue;
    }
    try {
      final result = await _convertBytes(
        file.readAsBytesSync(),
        source,
        target,
        name,
        options,
      );
      final path = _uniquePath(outputDir, result.suggestedFileName);
      await File(path).writeAsBytes(result.bytes, flush: true);
      stdout.writeln('已转换：$name → ${p.basename(path)}');
      ok++;
    } on ConversionException catch (error) {
      stderr.writeln('失败：$name：${error.message}');
      failed++;
    } catch (error) {
      stderr.writeln('失败：$name：$error');
      failed++;
    }
  }
  stdout.writeln('完成：成功 $ok，跳过 $skipped，失败 $failed，输出目录：$outputDir');
  if (failed > 0) exitCode = 2;
}

Future<void> _extract(List<String> args) async {
  final positional = <String>[];
  String? out;
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '-o' || args[i] == '--out') {
      if (i + 1 >= args.length) throw FormatException('--out 缺少目录。');
      out = args[++i];
    } else if (args[i].startsWith('-')) {
      throw FormatException('未知选项：${args[i]}');
    } else {
      positional.add(args[i]);
    }
  }
  if (positional.length != 1) {
    throw FormatException('用法：astra extract <ZIP 文件> [--out <输出目录>]');
  }
  final zipFile = File(positional.first);
  if (!zipFile.existsSync()) {
    throw FormatException('ZIP 文件不存在：${positional.first}');
  }
  final entries = ZipTools.extract(zipFile.readAsBytesSync());
  final outputDir = out ?? p.join(zipFile.parent.path, p.basenameWithoutExtension(zipFile.path));
  await Directory(outputDir).create(recursive: true);
  for (final entry in entries) {
    final path = p.joinAll([outputDir, ...entry.name.split('/')]);
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(entry.bytes, flush: true);
  }
  stdout.writeln('已解压 ${entries.length} 个文件到：$outputDir');
}

String _uniquePath(String folder, String fileName) {
  var path = p.join(folder, fileName);
  if (!File(path).existsSync() && !Directory(path).existsSync()) return path;
  final stem = p.basenameWithoutExtension(fileName);
  final ext = p.extension(fileName);
  var index = 1;
  while (File(path).existsSync() || Directory(path).existsSync()) {
    path = p.join(folder, '$stem ($index)$ext');
    index++;
  }
  return path;
}

// 保持 utf8 依赖用于潜在扩展（如读取编码文件）。
// ignore: unused_element
String _decode(Uint8List bytes) => utf8.decode(bytes, allowMalformed: true);
