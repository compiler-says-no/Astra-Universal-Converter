import 'package:converter_core/converter_core.dart';
import 'package:flutter/material.dart';

class FormatVisual {
  const FormatVisual(this.icon, this.color, this.shortLabel);

  final IconData icon;
  final Color color;
  final String shortLabel;

  static FormatVisual of(FileFormat format) {
    switch (format) {
      case FileFormat.docx:
        return const FormatVisual(Icons.description_rounded, Color(0xFF2A5BD7), 'DOCX');
      case FileFormat.xlsx:
        return const FormatVisual(Icons.table_chart_rounded, Color(0xFF12805C), 'XLSX');
      case FileFormat.pptx:
        return const FormatVisual(Icons.slideshow_rounded, Color(0xFFD97706), 'PPTX');
      case FileFormat.pdf:
        return const FormatVisual(Icons.picture_as_pdf_rounded, Color(0xFFD93B30), 'PDF');
      case FileFormat.txt:
        return const FormatVisual(Icons.notes_rounded, Color(0xFF5B6478), 'TXT');
      case FileFormat.md:
        return const FormatVisual(Icons.code_rounded, Color(0xFF6D4AC7), 'MD');
      case FileFormat.html:
        return const FormatVisual(Icons.public_rounded, Color(0xFF0E7490), 'HTML');
      case FileFormat.csv:
        return const FormatVisual(Icons.grid_on_rounded, Color(0xFF15803D), 'CSV');
      case FileFormat.epub:
        return const FormatVisual(Icons.menu_book_rounded, Color(0xFF8B5CF6), 'EPUB');
      case FileFormat.srt:
        return const FormatVisual(Icons.subtitles_rounded, Color(0xFF0F766E), 'SRT');
      case FileFormat.vtt:
        return const FormatVisual(Icons.subtitles_rounded, Color(0xFF0D9488), 'VTT');
      case FileFormat.ass:
        return const FormatVisual(Icons.subtitles_rounded, Color(0xFF14B8A6), 'ASS');
      case FileFormat.png:
        return const FormatVisual(Icons.image_rounded, Color(0xFF7C3AED), 'PNG');
      case FileFormat.jpg:
        return const FormatVisual(Icons.photo_rounded, Color(0xFFEA580C), 'JPG');
      case FileFormat.gif:
        return const FormatVisual(Icons.gif_box_rounded, Color(0xFFDB2777), 'GIF');
      case FileFormat.webp:
        return const FormatVisual(Icons.photo_library_rounded, Color(0xFF0891B2), 'WEBP');
      case FileFormat.heic:
        return const FormatVisual(Icons.photo_camera_rounded, Color(0xFF2563EB), 'HEIC');
      case FileFormat.avif:
        return const FormatVisual(Icons.photo_size_select_actual_rounded, Color(0xFF7E22CE), 'AVIF');
      case FileFormat.json:
        return const FormatVisual(Icons.data_object_rounded, Color(0xFFB45309), 'JSON');
      case FileFormat.yaml:
        return const FormatVisual(Icons.subject_rounded, Color(0xFF9333EA), 'YAML');
      case FileFormat.toml:
        return const FormatVisual(Icons.settings_suggest_rounded, Color(0xFF0F766E), 'TOML');
      case FileFormat.xml:
        return const FormatVisual(Icons.code_rounded, Color(0xFF475569), 'XML');
      case FileFormat.geojson:
        return const FormatVisual(Icons.public_rounded, Color(0xFF0E7490), 'GEOJSON');
      case FileFormat.kml:
        return const FormatVisual(Icons.map_rounded, Color(0xFF15803D), 'KML');
      case FileFormat.gpx:
        return const FormatVisual(Icons.route_rounded, Color(0xFFB91C1C), 'GPX');
      case FileFormat.stl:
        return const FormatVisual(Icons.view_in_ar_rounded, Color(0xFF2563EB), 'STL');
      case FileFormat.obj:
        return const FormatVisual(Icons.category_rounded, Color(0xFF7C3AED), 'OBJ');
      case FileFormat.glb:
        return const FormatVisual(Icons.view_in_ar_outlined, Color(0xFFDB2777), 'GLB');
      case FileFormat.zip:
        return const FormatVisual(Icons.folder_zip_rounded, Color(0xFFCA8A04), 'ZIP');
    }
  }
}

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
}

String formatTime(DateTime time) {
  final now = DateTime.now();
  final local = time.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  if (now.year == local.year && now.month == local.month && now.day == local.day) {
    return '今天 ${two(local.hour)}:${two(local.minute)}';
  }
  if (now.year == local.year) {
    return '${local.month}月${local.day}日 ${two(local.hour)}:${two(local.minute)}';
  }
  return '${local.year}-${two(local.month)}-${two(local.day)}';
}
