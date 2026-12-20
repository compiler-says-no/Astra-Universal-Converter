import 'dart:convert';
import 'dart:io';

import 'package:converter_core/converter_core.dart';
import 'package:path_provider/path_provider.dart';

/// 图片转换预设：长边上限、质量、灰度与裁剪。
class ImagePreset {
  ImagePreset({
    required this.name,
    this.quality = 88,
    this.maxDimension = 0,
    this.grayscale = false,
    this.crop = const ImageCrop(),
    this.builtIn = false,
  });

  final String name;
  final int quality;
  final int maxDimension;
  final bool grayscale;
  final ImageCrop crop;
  final bool builtIn;

  Map<String, dynamic> toJson() => {
        'name': name,
        'quality': quality,
        'maxDimension': maxDimension,
        'grayscale': grayscale,
        'crop': crop.toJson(),
      };

  static ImagePreset? fromJson(dynamic json) {
    if (json is! Map) return null;
    final name = (json['name'] as String?)?.trim();
    if (name == null || name.isEmpty) return null;
    return ImagePreset(
      name: name,
      quality: ((json['quality'] as num?)?.toInt() ?? 88).clamp(1, 100),
      maxDimension: ((json['maxDimension'] as num?)?.toInt() ?? 0).clamp(0, 16384),
      grayscale: json['grayscale'] as bool? ?? false,
      crop: ImageCrop.fromJson(json['crop']),
    );
  }
}

/// 预设仅保存在本机；导入/导出使用 JSON 文件，不依赖任何在线服务。
class PresetStore {
  static final List<ImagePreset> builtIns = [
    ImagePreset(name: '原始尺寸', quality: 88, builtIn: true),
    ImagePreset(name: '网页 1920', quality: 85, maxDimension: 1920, builtIn: true),
    ImagePreset(name: '聊天 1280', quality: 82, maxDimension: 1280, builtIn: true),
    ImagePreset(
      name: '头像 800（1:1）',
      quality: 88,
      maxDimension: 800,
      crop: const ImageCrop(left: 0.25, top: 0, right: 0.75, bottom: 1),
      builtIn: true,
    ),
    ImagePreset(name: '黑白扫描', quality: 90, grayscale: true, builtIn: true),
  ];

  static Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    final folder = Directory('${dir.path}/UniversalConverter');
    if (!folder.existsSync()) folder.createSync(recursive: true);
    return File('${folder.path}/presets.json');
  }

  static Future<List<ImagePreset>> load() async {
    try {
      final file = await _file();
      if (!file.existsSync()) return [];
      final raw = jsonDecode(await file.readAsString());
      return _parseList(raw);
    } catch (_) {
      return [];
    }
  }

  static Future<void> save(List<ImagePreset> presets) async {
    try {
      final file = await _file();
      await file.writeAsString(
        jsonEncode([for (final preset in presets) preset.toJson()]),
      );
    } catch (_) {
      // 预设保存失败不影响转换。
    }
  }

  static String exportJson(List<ImagePreset> presets) {
    return const JsonEncoder.withIndent('  ').convert({
      'format': 'astra-presets',
      'version': 1,
      'presets': [for (final preset in presets) preset.toJson()],
    });
  }

  static List<ImagePreset> importJson(String text) {
    dynamic raw;
    try {
      raw = jsonDecode(text);
    } catch (_) {
      throw const FormatException('预设文件不是有效的 JSON。');
    }
    final list = raw is Map ? raw['presets'] : raw;
    final presets = _parseList(list);
    if (presets.isEmpty) {
      throw const FormatException('预设文件中没有可用的预设。');
    }
    return presets;
  }

  static List<ImagePreset> _parseList(dynamic raw) {
    if (raw is! List) return [];
    return raw
        .map(ImagePreset.fromJson)
        .whereType<ImagePreset>()
        .toList();
  }
}
