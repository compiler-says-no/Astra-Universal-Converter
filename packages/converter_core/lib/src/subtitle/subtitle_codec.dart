import '../formats.dart';

/// 一条字幕：起止时间 + 纯文本（可包含换行）。
class SubtitleCue {
  const SubtitleCue({
    required this.start,
    required this.end,
    required this.text,
  });

  final Duration start;
  final Duration end;
  final String text;
}

/// 与格式无关的字幕文档。
class SubtitleDocument {
  const SubtitleDocument(this.cues);

  final List<SubtitleCue> cues;
}

/// SRT / WebVTT / ASS 三种常见字幕格式的解析与生成。
class SubtitleCodec {
  static SubtitleDocument parse(String content, FileFormat format) {
    final normalized = content
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceFirst('\uFEFF', '');
    switch (format) {
      case FileFormat.srt:
        return _parseSrt(normalized);
      case FileFormat.vtt:
        return _parseVtt(normalized);
      case FileFormat.ass:
        return _parseAss(normalized);
      default:
        throw FormatException('${format.label} 不是字幕格式。');
    }
  }

  static String write(SubtitleDocument document, FileFormat format) {
    switch (format) {
      case FileFormat.srt:
        return _writeSrt(document);
      case FileFormat.vtt:
        return _writeVtt(document);
      case FileFormat.ass:
        return _writeAss(document);
      default:
        throw FormatException('${format.label} 不是字幕格式。');
    }
  }

  /// 只保留台词文本，丢弃时间轴。
  static String toPlainText(SubtitleDocument document) {
    return document.cues
        .map((cue) => cue.text.trim())
        .where((text) => text.isNotEmpty)
        .join('\n');
  }

  // ---------------------------------------------------------------- 解析

  static SubtitleDocument _parseSrt(String content) {
    final cues = <SubtitleCue>[];
    final blocks = content.split(RegExp(r'\n{2,}'));
    final arrow = RegExp(r'(\d{1,2}:\d{2}:\d{2}[,.]\d{1,3})\s*-->\s*(\d{1,2}:\d{2}:\d{2}[,.]\d{1,3})');
    for (final block in blocks) {
      final lines = block.split('\n');
      var timingIndex = -1;
      RegExpMatch? match;
      for (var i = 0; i < lines.length; i++) {
        final found = arrow.firstMatch(lines[i]);
        if (found != null) {
          timingIndex = i;
          match = found;
          break;
        }
      }
      if (match == null || timingIndex < 0) continue;
      final text = lines
          .skip(timingIndex + 1)
          .map(_stripTags)
          .join('\n')
          .trim();
      if (text.isEmpty) continue;
      final start = _parseClock(match.group(1)!);
      final end = _parseClock(match.group(2)!);
      if (end <= start) continue;
      cues.add(SubtitleCue(start: start, end: end, text: text));
    }
    return SubtitleDocument(cues);
  }

  static SubtitleDocument _parseVtt(String content) {
    final cues = <SubtitleCue>[];
    final arrow = RegExp(r'(\d{1,2}:)?\d{1,2}:\d{2}\.\d{3}\s*-->\s*(\d{1,2}:)?\d{1,2}:\d{2}\.\d{3}');
    final timing = RegExp(r'((?:\d{1,2}:)?\d{1,2}:\d{2}\.\d{3})\s*-->\s*((?:\d{1,2}:)?\d{1,2}:\d{2}\.\d{3})');
    final blocks = content.split(RegExp(r'\n{2,}'));
    for (final block in blocks) {
      final trimmed = block.trim();
      if (trimmed.isEmpty) continue;
      if (trimmed.startsWith('WEBVTT') || trimmed.startsWith('NOTE') ||
          trimmed.startsWith('STYLE') || trimmed.startsWith('REGION')) {
        continue;
      }
      final lines = block.split('\n');
      var timingIndex = -1;
      RegExpMatch? match;
      for (var i = 0; i < lines.length; i++) {
        if (!arrow.hasMatch(lines[i])) continue;
        final found = timing.firstMatch(lines[i]);
        if (found != null) {
          timingIndex = i;
          match = found;
          break;
        }
      }
      if (match == null || timingIndex < 0) continue;
      final text = lines
          .skip(timingIndex + 1)
          .map(_stripTags)
          .join('\n')
          .trim();
      if (text.isEmpty) continue;
      final start = _parseClock(match.group(1)!);
      final end = _parseClock(match.group(2)!);
      if (end <= start) continue;
      cues.add(SubtitleCue(start: start, end: end, text: text));
    }
    return SubtitleDocument(cues);
  }

  static SubtitleDocument _parseAss(String content) {
    final cues = <SubtitleCue>[];
    final lines = content.split('\n');
    var inEvents = false;
    var textIndex = 9;
    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.startsWith('[')) {
        inEvents = line.toLowerCase() == '[events]';
        continue;
      }
      if (!inEvents) continue;
      if (line.toLowerCase().startsWith('format:')) {
        final fields = line
            .substring(line.indexOf(':') + 1)
            .split(',')
            .map((field) => field.trim().toLowerCase())
            .toList();
        final index = fields.indexOf('text');
        if (index >= 0) textIndex = index;
        continue;
      }
      if (!line.toLowerCase().startsWith('dialogue:')) continue;
      final parts = _splitAssFields(line.substring(line.indexOf(':') + 1), textIndex + 1);
      if (parts.length <= textIndex) continue;
      final start = _parseClock(parts[1].trim());
      final end = _parseClock(parts[2].trim());
      if (end <= start) continue;
      final text = _cleanAssText(parts[textIndex]);
      if (text.trim().isEmpty) continue;
      cues.add(SubtitleCue(start: start, end: end, text: text.trim()));
    }
    cues.sort((a, b) => a.start.compareTo(b.start));
    return SubtitleDocument(cues);
  }

  // ---------------------------------------------------------------- 生成

  static String _writeSrt(SubtitleDocument document) {
    final buffer = StringBuffer();
    for (var i = 0; i < document.cues.length; i++) {
      final cue = document.cues[i];
      buffer.writeln('${i + 1}');
      buffer.writeln('${_formatClock(cue.start, ',')} --> ${_formatClock(cue.end, ',')}');
      buffer.writeln(cue.text.trim());
      buffer.writeln();
    }
    return '${buffer.toString().trimRight()}\n';
  }

  static String _writeVtt(SubtitleDocument document) {
    final buffer = StringBuffer('WEBVTT\n\n');
    for (var i = 0; i < document.cues.length; i++) {
      final cue = document.cues[i];
      buffer.writeln('${i + 1}');
      buffer.writeln('${_formatClock(cue.start, '.')} --> ${_formatClock(cue.end, '.')}');
      buffer.writeln(cue.text.trim());
      buffer.writeln();
    }
    return '${buffer.toString().trimRight()}\n';
  }

  static String _writeAss(SubtitleDocument document) {
    final buffer = StringBuffer()
      ..writeln('[Script Info]')
      ..writeln('ScriptType: v4.00+')
      ..writeln('WrapStyle: 0')
      ..writeln('ScaledBorderAndShadow: yes')
      ..writeln('PlayResX: 1920')
      ..writeln('PlayResY: 1080')
      ..writeln()
      ..writeln('[V4+ Styles]')
      ..writeln(
        'Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, '
        'OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, '
        'ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, '
        'Alignment, MarginL, MarginR, MarginV, Encoding',
      )
      ..writeln(
        'Style: Default,Microsoft YaHei,64,&H00FFFFFF,&H000000FF,&H00000000,'
        '&H64000000,0,0,0,0,100,100,0,0,1,3,1,2,20,20,40,1',
      )
      ..writeln()
      ..writeln('[Events]')
      ..writeln('Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text');
    for (final cue in document.cues) {
      final text = cue.text.trim().replaceAll('\n', r'\N');
      buffer.writeln(
        'Dialogue: 0,${_formatAssClock(cue.start)},${_formatAssClock(cue.end)},'
        'Default,,0,0,0,,$text',
      );
    }
    return buffer.toString();
  }

  // ---------------------------------------------------------------- 工具

  static Duration _parseClock(String value) {
    final cleaned = value.trim().replaceAll(',', '.');
    final parts = cleaned.split(':');
    var hours = 0;
    var minutes = 0;
    var secondsPart = 0.0;
    if (parts.length == 3) {
      hours = int.tryParse(parts[0]) ?? 0;
      minutes = int.tryParse(parts[1]) ?? 0;
      secondsPart = double.tryParse(parts[2]) ?? 0;
    } else if (parts.length == 2) {
      minutes = int.tryParse(parts[0]) ?? 0;
      secondsPart = double.tryParse(parts[1]) ?? 0;
    } else {
      secondsPart = double.tryParse(parts[0]) ?? 0;
    }
    final totalSeconds = secondsPart.floor();
    final fraction = ((secondsPart - totalSeconds) * 1000).round();
    return Duration(
      hours: hours,
      minutes: minutes,
      seconds: totalSeconds,
      milliseconds: fraction,
    );
  }

  static String _formatClock(Duration duration, String separator) {
    final total = duration.inMilliseconds;
    final hours = total ~/ 3600000;
    final minutes = (total % 3600000) ~/ 60000;
    final seconds = (total % 60000) ~/ 1000;
    final millis = total % 1000;
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(hours)}:${two(minutes)}:${two(seconds)}$separator'
        '${millis.toString().padLeft(3, '0')}';
  }

  static String _formatAssClock(Duration duration) {
    final total = duration.inMilliseconds;
    final hours = total ~/ 3600000;
    final minutes = (total % 3600000) ~/ 60000;
    final seconds = (total % 60000) ~/ 1000;
    final centis = ((total % 1000) / 10).round();
    String two(int value) => value.toString().padLeft(2, '0');
    return '$hours:${two(minutes)}:${two(seconds)}.${two(centis)}';
  }

  static List<String> _splitAssFields(String value, int maxFields) {
    final result = <String>[];
    var rest = value;
    while (result.length < maxFields - 1) {
      final comma = rest.indexOf(',');
      if (comma < 0) break;
      result.add(rest.substring(0, comma));
      rest = rest.substring(comma + 1);
    }
    result.add(rest);
    return result;
  }

  static String _cleanAssText(String text) {
    var value = text.replaceAll(RegExp(r'\{[^}]*\}'), '');
    value = value.replaceAll(r'\N', '\n').replaceAll(r'\n', '\n');
    value = value.replaceAll(r'\h', ' ');
    return value;
  }

  static String _stripTags(String text) {
    return text
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>');
  }
}
