import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../services/conversion_service.dart';
import '../services/media_service.dart';
import '../theme.dart';
import '../ui_helpers.dart';
import '../widgets/common.dart';

enum _MediaTab { convert, ocr }

enum _MediaKind { audio, video, extract }

class MediaPage extends StatefulWidget {
  const MediaPage({super.key});

  @override
  State<MediaPage> createState() => _MediaPageState();
}

class _MediaPageState extends State<MediaPage> {
  _MediaTab _tab = _MediaTab.convert;
  _MediaKind _kind = _MediaKind.audio;

  MediaFile? _file;
  String _audioFormat = 'm4a';
  int _bitrate = 192;
  String _container = 'mp4';
  String _quality = 'highest';
  String _videoTarget = 'video';
  bool _busy = false;
  String? _error;
  String? _resultPath;

  MediaFile? _ocrFile;
  String _language = 'auto';
  OcrResult? _ocrResult;
  bool _ocrBusy = false;
  String? _ocrError;

  bool get _supported => MediaService.isSupported;

  void _resetConvert() {
    _file = null;
    _error = null;
    _resultPath = null;
  }

  void _setTab(_MediaTab tab) {
    if (_busy || _ocrBusy) return;
    setState(() => _tab = tab);
  }

  void _setKind(_MediaKind kind) {
    if (_busy) return;
    setState(() {
      _kind = kind;
      _resetConvert();
    });
  }

  Future<void> _pick() async {
    if (_busy) return;
    try {
      final file = switch (_kind) {
        _MediaKind.audio => await MediaService.pickAudio(),
        _MediaKind.video => await MediaService.pickVideo(),
        _MediaKind.extract => await MediaService.pickVideo(),
      };
      if (file == null) return;
      setState(() {
        _file = file;
        _error = null;
        _resultPath = null;
      });
    } catch (error) {
      setState(() => _error = '$error');
    }
  }

  Future<void> _pickOcr() async {
    if (_ocrBusy) return;
    try {
      final file = await MediaService.pickOcrInput();
      if (file == null) return;
      setState(() {
        _ocrFile = file;
        _ocrResult = null;
        _ocrError = null;
      });
    } catch (error) {
      setState(() => _ocrError = '$error');
    }
  }

  String get _outputName {
    final stem = p.basenameWithoutExtension(_file?.name ?? '输出');
    return switch (_kind) {
      _MediaKind.audio => '$stem-转换.$_audioFormat',
      _MediaKind.video => switch (_videoTarget) {
        'gif' => '$stem.gif',
        'webp' => '$stem.webp',
        'frames' => '$stem-帧.zip',
        _ => '$stem-转换.$_container',
      },
      _MediaKind.extract => '$stem-音频.m4a',
    };
  }

  Future<void> _runConvert() async {
    final file = _file;
    if (_busy || file == null) {
      if (file == null) setState(() => _error = '请先选择文件。');
      return;
    }
    String? output;
    try {
      output = await MediaService.chooseSavePath(_outputName);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
      return;
    }
    if (output == null || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _resultPath = null;
    });
    try {
      final path = switch (_kind) {
        _MediaKind.audio => await MediaService.convertAudio(
          input: file.path,
          output: output,
          format: _audioFormat,
          bitrate: _bitrate * 1000,
        ),
        _MediaKind.video => switch (_videoTarget) {
          'gif' => await MediaService.videoToAnimation(
              input: file.path,
              output: output,
              format: 'gif',
            ),
          'webp' => await MediaService.videoToAnimation(
              input: file.path,
              output: output,
              format: 'webp',
            ),
          'frames' => await MediaService.extractVideoFramesZip(
              input: file.path,
              output: output,
            ),
          _ => await MediaService.convertVideo(
              input: file.path,
              output: output,
              preset: _quality,
            ),
        },
        _MediaKind.extract => await MediaService.extractAudio(
          input: file.path,
          output: output,
        ),
      };
      if (!mounted) return;
      setState(() => _resultPath = path);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runOcr() async {
    final file = _ocrFile;
    if (_ocrBusy) return;
    if (file == null) {
      setState(() => _ocrError = '请先选择图片或 PDF。');
      return;
    }
    setState(() {
      _ocrBusy = true;
      _ocrError = null;
      _ocrResult = null;
    });
    try {
      final result = await MediaService.ocr(
        path: file.path,
        language: _language,
      );
      if (!mounted) return;
      setState(() => _ocrResult = result);
    } catch (error) {
      if (mounted) setState(() => _ocrError = '$error');
    } finally {
      if (mounted) setState(() => _ocrBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 760;
        return SingleChildScrollView(
          padding: EdgeInsets.symmetric(
            horizontal: wide ? 40 : 20,
            vertical: wide ? 34 : 24,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 960),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '音视频 / OCR',
                    style: TextStyle(
                      fontSize: wide ? 28 : 23,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '音视频转码与文字识别使用 ${MediaService.engineDescription}，在本机完成，不联网、不上传。',
                    style: TextStyle(
                      fontSize: 14,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 26),
                  if (!_supported) ...[
                    _unsupportedCard(),
                    const SizedBox(height: 34),
                  ] else ...[
                    SegmentedButton<_MediaTab>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(
                          value: _MediaTab.convert,
                          icon: Icon(Icons.graphic_eq_rounded, size: 17),
                          label: Text('音视频转换'),
                        ),
                        ButtonSegment(
                          value: _MediaTab.ocr,
                          icon: Icon(Icons.document_scanner_outlined, size: 17),
                          label: Text('OCR 文字识别'),
                        ),
                      ],
                      selected: {_tab},
                      onSelectionChanged: (values) => _setTab(values.first),
                    ),
                    const SizedBox(height: 18),
                    if (_tab == _MediaTab.convert)
                      _convertPanel()
                    else
                      _ocrPanel(),
                    const SizedBox(height: 34),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _unsupportedCard() {
    return AppCard(
      color: AppColors.warningBg,
      borderColor: Color(0xFFF3DDB4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.devices_other_rounded,
                size: 19,
                color: AppColors.warning,
              ),
              SizedBox(width: 8),
              Text(
                '当前平台未接入音视频与 OCR',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: AppColors.warning,
                ),
              ),
            ],
          ),
          SizedBox(height: 10),
          Text(
            'Windows、macOS、Android 与 iOS 提供原生实现。'
            '当前平台的文档、PDF、EPUB、字幕、编码与图片转换仍然可用。',
            style: TextStyle(fontSize: 12.5, height: 1.7),
          ),
        ],
      ),
    );
  }

  Widget _convertPanel() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SegmentedButton<_MediaKind>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                    value: _MediaKind.audio,
                    icon: Icon(Icons.audiotrack_rounded, size: 17),
                    label: Text('音频'),
                  ),
                  ButtonSegment(
                    value: _MediaKind.video,
                    icon: Icon(Icons.movie_outlined, size: 17),
                    label: Text('视频'),
                  ),
                  ButtonSegment(
                    value: _MediaKind.extract,
                    icon: Icon(Icons.music_note_rounded, size: 17),
                    label: Text('提取音轨'),
                  ),
                ],
                selected: {_kind},
                onSelectionChanged: (values) => _setKind(values.first),
              ),
              const SizedBox(height: 20),
              _fileArea(),
              const SizedBox(height: 18),
              if (_kind == _MediaKind.audio) _audioOptions(),
              if (_kind == _MediaKind.video) _videoOptions(),
              if (_kind == _MediaKind.extract) _extractNote(),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      switch (_kind) {
                        _MediaKind.audio =>
                          MediaService.isMobile
                              ? '转换结果保存到应用文档目录，可随后通过系统分享。'
                              : '首次点击会先选择保存位置，随后由系统在本机转码。',
                        _MediaKind.video =>
                          MediaService.isMobile
                              ? '导出到应用文档目录，可随后通过系统分享；不会把视频整段读进内存。'
                              : '导出直接写入你选择的位置，不会把视频整段读进内存。',
                        _MediaKind.extract => '从视频中提取音轨并保存为 M4A（AAC）。',
                      },
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  FilledButton.icon(
                    onPressed: _busy ? null : _runConvert,
                    icon: const Icon(Icons.play_arrow_rounded, size: 19),
                    label: Text(_busy ? '处理中…' : '开始转换'),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (_busy) ...[
          const SizedBox(height: 16),
          const AppCard(
            child: Row(
              children: [
                SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2.2),
                ),
                SizedBox(width: 12),
                Text('正在本机处理媒体文件…'),
              ],
            ),
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 16),
          _errorCard(_error!),
        ],
        if (_resultPath != null) ...[
          const SizedBox(height: 16),
          _resultCard(_resultPath!),
        ],
        const SizedBox(height: 20),
        Text(
          MediaService.formatNote,
          style: TextStyle(
            fontSize: 11.5,
            height: 1.6,
            color: AppColors.textSecondary,
          ),
        ),
      ],
    );
  }

  Widget _fileArea() {
    final file = _file;
    if (file == null) {
      return InkWell(
        onTap: _busy ? null : _pick,
        borderRadius: BorderRadius.circular(12),
        child: DashedRoundedBorder(
          color: AppColors.border,
          radius: 12,
          child: SizedBox(
            height: 150,
            width: double.infinity,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.upload_file_rounded,
                  size: 30,
                  color: AppColors.primary,
                ),
                const SizedBox(height: 10),
                Text(
                  switch (_kind) {
                    _MediaKind.audio => '选择音频文件',
                    _MediaKind.video => '选择视频文件',
                    _MediaKind.extract => '选择要提取音轨的视频',
                  },
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  switch (_kind) {
                    _MediaKind.audio =>
                      MediaService.audioInputExtensions
                          .map((extension) => extension.toUpperCase())
                          .join(' / '),
                    _MediaKind.video =>
                      MediaService.videoInputExtensions
                          .map((extension) => extension.toUpperCase())
                          .join(' / '),
                    _MediaKind.extract =>
                      MediaService.videoInputExtensions
                          .map((extension) => extension.toUpperCase())
                          .join(' / '),
                  },
                  style: TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
          decoration: BoxDecoration(
            color: AppColors.background,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              Icon(
                _kind == _MediaKind.audio
                    ? Icons.audiotrack_rounded
                    : Icons.movie_rounded,
                size: 20,
                color: AppColors.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      file.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _describe(file),
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '移除',
                onPressed: _busy ? null : () => setState(_resetConvert),
                icon: const Icon(Icons.close_rounded, size: 17),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        OutlinedButton.icon(
          onPressed: _busy ? null : _pick,
          icon: const Icon(Icons.swap_horiz_rounded, size: 18),
          label: const Text('更换文件'),
        ),
      ],
    );
  }

  String _describe(MediaFile file) {
    final parts = <String>[formatBytes(file.size)];
    if (file.duration > 0) parts.add(_formatDuration(file.duration));
    if (file.hasVideo) parts.add('含视频轨');
    if (file.hasAudio) parts.add('含音频轨');
    return parts.join(' · ');
  }

  Widget _audioOptions() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '输出格式',
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final option
                in [
                  ('m4a', 'M4A（AAC）'),
                  ('alac', 'ALAC（无损）'),
                  ('wav', 'WAV'),
                  ('aiff', 'AIFF'),
                  ('caf', 'CAF'),
                ].where(
                  (option) =>
                      MediaService.audioOutputFormats.contains(option.$1),
                ))
              ChoiceChip(
                label: Text(option.$2),
                selected: _audioFormat == option.$1,
                onSelected: _busy
                    ? null
                    : (_) => setState(() {
                        _audioFormat = option.$1;
                        _resultPath = null;
                      }),
              ),
          ],
        ),
        if (_audioFormat == 'm4a' && MediaService.supportsAudioBitrate) ...[
          const SizedBox(height: 16),
          const Text(
            'AAC 码率',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              for (final rate in const [128, 192, 256, 320])
                ChoiceChip(
                  label: Text('$rate kbps'),
                  selected: _bitrate == rate,
                  onSelected: _busy
                      ? null
                      : (_) => setState(() => _bitrate = rate),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _videoOptions() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '输出类型',
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final option in const [
              ('video', '视频（MP4 / MOV）'),
              ('gif', 'GIF 动图'),
              ('webp', 'WebP 动图'),
              ('frames', 'PNG 抽帧（ZIP）'),
            ])
              ChoiceChip(
                label: Text(option.$2),
                selected: _videoTarget == option.$1,
                onSelected: _busy
                    ? null
                    : (_) => setState(() {
                        _videoTarget = option.$1;
                        _resultPath = null;
                      }),
              ),
          ],
        ),
        const SizedBox(height: 16),
        if (_videoTarget != 'video') ...[
          Text(
            _videoTarget == 'frames'
                ? '抽帧默认每秒 1 帧、宽 1280 px、最多 60 帧，按 PNG 打包为 ZIP。'
                : '动图默认 12 fps、宽 480 px、最多 120 帧，帧由系统提取后编码；仅保留画面，不保留音轨。',
            style: TextStyle(
              fontSize: 11.5,
              height: 1.6,
              color: AppColors.textSecondary,
            ),
          ),
        ] else ...[
          const Text(
            '输出容器',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              for (final option in [('mp4', 'MP4'), ('mov', 'MOV')].where(
                (option) => MediaService.videoContainers.contains(option.$1),
              ))
                ChoiceChip(
                  label: Text(option.$2),
                  selected: _container == option.$1,
                  onSelected: _busy
                      ? null
                      : (_) => setState(() {
                          _container = option.$1;
                          _resultPath = null;
                        }),
                ),
            ],
          ),
          const SizedBox(height: 16),
          const Text(
            '分辨率',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final option in [
                ('highest', Platform.isWindows ? '自动质量' : '最高质量'),
                ('1080p', '1080p'),
                ('720p', '720p'),
                ('540p', '540p'),
              ].where((option) => MediaService.videoPresets.contains(option.$1)))
                ChoiceChip(
                  label: Text(option.$2),
                  selected: _quality == option.$1,
                  onSelected: _busy
                      ? null
                      : (_) => setState(() => _quality = option.$1),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            '画质预设由系统决定编码参数；4K 素材选 1080p / 720p 可显著减小体积。',
            style: TextStyle(
              fontSize: 11.5,
              height: 1.6,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ],
    );
  }

  Widget _extractNote() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        '提取出的音轨为 M4A（AAC），适合直接播放、转字幕或做语音识别的前置音频。',
        style: TextStyle(
          fontSize: 12,
          height: 1.6,
          color: AppColors.textSecondary,
        ),
      ),
    );
  }

  Widget _ocrPanel() {
    final file = _ocrFile;
    final result = _ocrResult;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (file == null)
                InkWell(
                  onTap: _ocrBusy ? null : _pickOcr,
                  borderRadius: BorderRadius.circular(12),
                  child: DashedRoundedBorder(
                    color: AppColors.border,
                    radius: 12,
                    child: SizedBox(
                      height: 150,
                      width: double.infinity,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.document_scanner_outlined,
                            size: 30,
                            color: AppColors.primary,
                          ),
                          SizedBox(height: 10),
                          Text(
                            '选择图片或扫描版 PDF',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          SizedBox(height: 4),
                          Text(
                            MediaService.ocrInputExtensions
                                .map((extension) => extension.toUpperCase())
                                .join(' / '),
                            style: TextStyle(
                              fontSize: 11.5,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              else
                Container(
                  padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
                  decoration: BoxDecoration(
                    color: AppColors.background,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        file.isPdf
                            ? Icons.picture_as_pdf_rounded
                            : Icons.image_rounded,
                        size: 20,
                        color: file.isPdf
                            ? const Color(0xFFD93B30)
                            : AppColors.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          file.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Text(
                        formatBytes(file.size),
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      IconButton(
                        tooltip: '移除',
                        onPressed: _ocrBusy
                            ? null
                            : () => setState(() {
                                _ocrFile = null;
                                _ocrResult = null;
                                _ocrError = null;
                              }),
                        icon: const Icon(Icons.close_rounded, size: 17),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 16),
              const Text(
                '识别语言',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  for (final option in [
                    ('auto', Platform.isWindows ? '自动（优先中文）' : '自动检测'),
                    ('zh', '中文（简体）'),
                    ('en', '英文'),
                  ])
                    ChoiceChip(
                      label: Text(option.$2),
                      selected: _language == option.$1,
                      onSelected: _ocrBusy
                          ? null
                          : (_) => setState(() => _language = option.$1),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      file == null
                          ? '扫描件与截图都可以；PDF 会逐页渲染后识别。'
                          : '将在本机逐页识别，不上传任何内容。',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  FilledButton.icon(
                    onPressed: _ocrBusy ? null : _runOcr,
                    icon: const Icon(Icons.text_snippet_outlined, size: 18),
                    label: Text(_ocrBusy ? '识别中…' : '开始识别'),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (_ocrBusy) ...[
          const SizedBox(height: 16),
          const AppCard(
            child: Row(
              children: [
                SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2.2),
                ),
                SizedBox(width: 12),
                Text('正在本地识别文字…'),
              ],
            ),
          ),
        ],
        if (_ocrError != null) ...[
          const SizedBox(height: 16),
          _errorCard(_ocrError!),
        ],
        if (result != null) ...[
          const SizedBox(height: 16),
          _ocrResultCard(result),
        ],
        const SizedBox(height: 20),
        Text(
          MediaService.ocrNote,
          style: TextStyle(
            fontSize: 11.5,
            height: 1.6,
            color: AppColors.textSecondary,
          ),
        ),
      ],
    );
  }

  Widget _ocrResultCard(OcrResult result) {
    final text = result.text;
    final empty = text.trim().isEmpty;
    return AppCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                empty ? Icons.info_outline_rounded : Icons.check_circle_rounded,
                color: empty ? AppColors.warning : AppColors.success,
                size: 20,
              ),
              const SizedBox(width: 8),
              const Text(
                '识别完成',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              Text(
                '${result.pages} 页 · ${text.characters.length} 字',
                style: TextStyle(
                  fontSize: 11.5,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (empty)
            const Text(
              '没有识别到文字。可能是图片过于模糊、文字太小，或者 PDF 页面上只有图形。',
              style: TextStyle(fontSize: 12.5, height: 1.6),
            )
          else
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxHeight: 380),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.border),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  text,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.75,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
            ),
          if (!empty) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 10,
              children: [
                OutlinedButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: text));
                    if (!mounted) return;
                    ScaffoldMessenger.of(
                      context,
                    ).showSnackBar(const SnackBar(content: Text('文字已复制到剪贴板')));
                  },
                  icon: const Icon(Icons.copy_rounded, size: 17),
                  label: const Text('复制文字'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _saveText(text),
                  icon: const Icon(Icons.save_alt_rounded, size: 17),
                  label: const Text('保存为 TXT'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _saveText(String text) async {
    final stem = p.basenameWithoutExtension(_ocrFile?.name ?? '识别结果');
    try {
      final path = await ConversionService.saveResult(
        bytes: Uint8List.fromList(utf8.encode(text)),
        fileName: '$stem-识别文字.txt',
      );
      if (!mounted || path == null) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('已保存到 $path')));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('保存失败：$error')));
    }
  }

  Widget _errorCard(String message) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.dangerBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.danger.withValues(alpha: 0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.error_outline_rounded,
            color: AppColors.danger,
            size: 20,
          ),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.55,
                color: AppColors.danger,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _resultCard(String path) {
    return AppCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.check_circle_rounded,
                color: AppColors.success,
                size: 20,
              ),
              SizedBox(width: 8),
              Text(
                '转换完成',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            path,
            style: TextStyle(
              fontSize: 12,
              color: AppColors.textSecondary,
            ),
          ),
          SizedBox(height: 14),
          Wrap(
            spacing: 10,
            children: [
              Builder(
                builder: (buttonContext) => OutlinedButton.icon(
                  onPressed: () {
                    final box = buttonContext.findRenderObject() as RenderBox?;
                    final origin = box == null
                        ? Rect.zero
                        : box.localToGlobal(Offset.zero) & box.size;
                    ConversionService.shareFile(path, origin: origin);
                  },
                  icon: const Icon(Icons.ios_share_rounded, size: 17),
                  label: const Text('分享'),
                ),
              ),
              if (ConversionService.isDesktop)
                OutlinedButton.icon(
                  onPressed: () => ConversionService.revealInFolder(path),
                  icon: const Icon(Icons.folder_open_rounded, size: 17),
                  label: const Text('在文件夹中显示'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

String _formatDuration(double seconds) {
  final total = seconds.round();
  final hours = total ~/ 3600;
  final minutes = total % 3600 ~/ 60;
  final secs = total % 60;
  String two(int value) => value.toString().padLeft(2, '0');
  if (hours > 0) return '$hours:${two(minutes)}:${two(secs)}';
  return '$minutes:${two(secs)}';
}
