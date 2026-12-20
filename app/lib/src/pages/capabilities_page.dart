import 'package:converter_core/converter_core.dart';
import 'package:flutter/material.dart';

import '../theme.dart';
import '../ui_helpers.dart';
import '../widgets/common.dart';

class CapabilitiesPage extends StatelessWidget {
  const CapabilitiesPage({super.key});

  static const _notSupported = [
    'PDF → Excel：不推断表格线与单元格，只提供 Word / PPT / Markdown 的段落近似。',
    'PDF 版面还原不包含图片、表格线、浮动对象与精确坐标。',
    'Word ↔ Excel 互转：表格结构和文档结构无法无损映射。',
    '扫描版 PDF 的直接文本提取（需要 OCR 时请到「音视频 / OCR」页）。',
    '加密 PDF 的合并 / 拆分 / 旋转：需先用「PDF 工具箱 → 解密」解锁。',
    '旧版 .doc / .xls / .ppt、宏文档（.docm/.xlsm）与加密 Office 文件。',
    'HEIC / AVIF 输入解码当前只在 macOS 提供；其他平台请先转成 PNG / JPEG。',
    'MKV / AVI / WebM 转码、MP3 编码、视频剪辑与 OCR 版面还原。',
    '受 DRM 保护的 EPUB / 电子书：只做检测并明确拒绝，不做任何解密或绕过。',
  ];

  static const _notes = [
    '所有格式解析与生成都由纯 Dart 代码完成，不调用 LibreOffice、Office COM、系统打印服务或任何在线接口。',
    '转换在后台 isolate 中执行，转换期间文件不离开设备；最近转换记录也只写入本机应用目录。',
    '转换为 PDF 时使用随应用打包的开源中文字体（LXGW WenKai Lite），字体按需子集化嵌入，不依赖系统字体。',
    'EPUB 会保留内嵌图片、封面、脚注与常用排版样式（对齐、颜色、粗斜体、下划线、上下标、高亮、字号）；音频/视频在 EPUB/HTML/Markdown 中保留，其余格式以占位文字代替；脚本只检测不执行；受 DRM 保护的文件会被拒绝。',
    'HTML/EPUB 的 CSS 支持组合器（空格、>、+、~）、属性选择器与常用伪类（:first-child、:nth-child 等），并按优先级层叠。',
    'DOCX 转换会保留正文图片与常用字符样式；图表、文本框、批注、页眉页脚与精确分页不保证还原。',
    'PPTX 生成采用 16:9 空白版式，按标题层级分页，正文为文本框、表格为 DrawingML 表格；不保留原文件的图片、图表、动画、母版与精确版面。',
    '图片转换只保留第一帧动图；JPEG 不含透明通道。图片可转为 PDF（一图一页，首页转换与 PDF 工具箱均支持多图合成）。字幕转换只保留时间轴与台词，ASS 样式与特效不保留。',
    '结构化数据（JSON / YAML / TOML / XML）按表格展开，嵌套对象以 JSON 文本保存在单元格；地理格式只保留点要素，线与面按首个坐标近似；3D 转换只保留三角网格顶点，材质、纹理、UV、动画与节点变换不保留。',
    'PDF 工具箱的合并、拆分、提取页面与旋转只重组页面对象，不重新渲染，清晰度不变；PDF 转图片使用系统渲染器逐页栅格化，文字不可再选中；压缩会重新编码页面图片；加密/解密当前只在 macOS 提供。',
    'PDF 作为输入时按文字位置与字号近似重建段落、标题层级与分页；表格线、图片与精确排版不还原。',
    '音视频与 OCR 在 macOS/iOS 使用 AVFoundation、Vision 与 PDFKit，Windows 使用 MediaTranscoder、Windows OCR 与 PDF API，Android 使用 Media3、PdfRenderer 与随应用打包的 ML Kit 模型；全程离线。',
  ];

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
                    '能力说明',
                    style: TextStyle(
                      fontSize: wide ? 28 : 23,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.5,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '文档互转、EPUB、字幕、图片（裁剪/灰度/预设）、结构化数据、地理数据、3D 网格、ZIP、文本编码、PDF 合并/拆分/提取/转图片/压缩/加密/预览，以及四平台本地的音视频转码、GIF/WebP/抽帧与 OCR。',
                    style: TextStyle(
                      fontSize: 14,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 26),
                  _matrixCard(),
                  const SizedBox(height: 18),
                  _mediaCard(),
                  const SizedBox(height: 18),
                  _platformCard(),
                  const SizedBox(height: 18),
                  _limitCard(),
                  const SizedBox(height: 18),
                  _privacyCard(),
                  const SizedBox(height: 34),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _matrixCard() {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionTitle('支持矩阵', subtitle: '行是输入格式，列是输出格式，圆点表示可以直接转换。'),
          const SizedBox(height: 18),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: _matrixTable(),
          ),
        ],
      ),
    );
  }

  Widget _matrixTable() {
    const formats = FileFormat.values;
    const cellWidth = 74.0;
    const labelWidth = 138.0;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            SizedBox(
              width: labelWidth,
              child: Text('输入 \\ 输出', style: _headStyle),
            ),
            for (final format in formats)
              SizedBox(
                width: cellWidth,
                child: Center(
                  child: Text(
                    format.extension.toUpperCase(),
                    style: _headStyle,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        for (final source in formats) ...[
          Container(height: 1, color: AppColors.border),
          Row(
            children: [
              SizedBox(
                width: labelWidth,
                height: 46,
                child: Row(
                  children: [
                    FormatBadge(
                      icon: FormatVisual.of(source).icon,
                      color: FormatVisual.of(source).color,
                      size: 24,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      source.extension.toUpperCase(),
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              for (final target in formats)
                SizedBox(
                  width: cellWidth,
                  height: 46,
                  child: Center(child: _matrixCell(source, target)),
                ),
            ],
          ),
        ],
        Container(height: 1, color: AppColors.border),
      ],
    );
  }

  Widget _matrixCell(FileFormat source, FileFormat target) {
    if (source == target) {
      return Container(
        width: 24,
        height: 24,
        decoration: BoxDecoration(
          color: AppColors.background,
          borderRadius: BorderRadius.circular(6),
        ),
      );
    }
    final supported = source.canConvertTo(target) ||
        (source == FileFormat.pdf &&
            (target == FileFormat.png || target == FileFormat.jpg));
    if (!supported) {
      return const Text(
        '·',
        style: TextStyle(fontSize: 16, color: Color(0xFFC9CFDC)),
      );
    }
    final approximate = source == FileFormat.pptx ||
        target == FileFormat.pdf ||
        target == FileFormat.pptx ||
        source == FileFormat.pdf;
    final message = target == FileFormat.pptx
        ? '支持，按标题生成基础幻灯片'
        : (source == FileFormat.pdf
            ? '支持，按文字位置近似重建版面'
            : (approximate ? '支持，排版为近似还原' : '支持'));
    return Tooltip(
      message: message,
      child: Icon(
        Icons.check_circle_rounded,
        size: 18,
        color: approximate ? AppColors.warning : AppColors.success,
      ),
    );
  }

  Widget _mediaCard() {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionTitle(
            '音视频与 OCR（四平台）',
            subtitle: '同一操作界面，分别调用系统媒体/OCR 后端；只展示真实实现的输出格式。',
          ),
          const SizedBox(height: 16),
          for (final row in const [
            (
              'macOS',
              '音频 → M4A / ALAC / WAV / AIFF / CAF / FLAC；视频 → MP4 / MOV / GIF / WebP / PNG 抽帧；Vision 图片与 PDF OCR。',
            ),
            (
              'Windows',
              '音频 → M4A / WAV / FLAC；视频 → MP4 / GIF / WebP / PNG 抽帧；Windows OCR 图片与 PDF OCR，语言包由系统提供。',
            ),
            (
              'Android',
              'Media3 音频 → M4A、视频 → MP4 / GIF / WebP / PNG 抽帧；离线 ML Kit 中文/英文 OCR，PDF 逐页渲染。',
            ),
            ('iOS', 'AVFoundation 音频 → M4A、视频 → MP4 / MOV / GIF / WebP / PNG 抽帧；Vision 图片与 PDF OCR。'),
            ('提取音轨', '四平台均可从系统支持的视频中导出 M4A（AAC）音轨。'),
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 68,
                    child: Text(
                      row.$1,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      row.$2,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.6,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '所有处理都在本机完成。源文件能否解码取决于系统编解码器；不支持或导出失败会明确报错，'
              '不会改用在线服务，也不会静默生成空文件。移动端结果保存在应用文档目录，通过系统分享导出。',
              style: TextStyle(
                fontSize: 12,
                height: 1.7,
                color: AppColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _platformCard() {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionTitle(
            '平台边界',
            subtitle: '文档类转换四端一致；音视频与 OCR 的输出格式按平台区分。',
          ),
          const SizedBox(height: 16),
          for (final row in const [
            ('macOS', '完整能力', '文档、音视频与 OCR 全部可用，支持保存对话框与系统分享。'),
            ('Windows', '完整能力', '文档、音视频与 OCR 可用；媒体格式与 OCR 语言取决于系统组件。'),
            ('Android', '完整能力', '文档、M4A/MP4 转码与离线 OCR 可用；结果通过系统分享导出。'),
            ('iOS', '完整能力', '文档、M4A/MP4/MOV 转码与 Vision OCR 可用；结果保存在应用沙盒。'),
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 88,
                    child: Text(
                      row.$1,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Container(
                    margin: const EdgeInsets.only(top: 1),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: row.$2 == '完整能力'
                          ? AppColors.successBg
                          : AppColors.warningBg,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      row.$2,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: row.$2 == '完整能力'
                            ? AppColors.success
                            : AppColors.warning,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      row.$3,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 4),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '文档、PDF、EPUB、字幕、编码、图片、结构化数据、地理数据、3D 网格与 ZIP 转换在四个平台上完全一致，差异只在文件选择与保存的系统交互上。'
              '音视频、GIF/WebP/抽帧与 OCR 已覆盖四平台，但输出格式、可选分辨率和 OCR 语言包按原生后端分别开放。'
              '桌面端额外提供默认保存到源文件旁、监控文件夹、光标处快捷转换环形菜单与全局快捷键（macOS ⌘⇧O / Windows Ctrl+Shift+O）；'
              'macOS 支持 Finder「打开方式」与右键服务「用 Astra 转换」，移动端支持系统“分享/用 Astra 打开”。',
              style: TextStyle(
                fontSize: 12,
                height: 1.6,
                color: AppColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _limitCard() {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionTitle('v1 明确不支持', subtitle: '这些组合不会假装支持，界面中也不会出现入口。'),
          const SizedBox(height: 14),
          for (final item in _notSupported)
            Padding(
              padding: const EdgeInsets.only(bottom: 9),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: EdgeInsets.only(top: 2),
                    child: Icon(
                      Icons.remove_circle_outline_rounded,
                      size: 14,
                      color: AppColors.danger,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      item,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.6,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 4),
          Text(
            '替代做法：需要高保真 PDF 或保留复杂排版时，请先用原生 Office 应用导出，再用本工具做文本、表格或 Markdown 层面的转换。',
            style: TextStyle(
              fontSize: 12,
              height: 1.6,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _privacyCard() {
    return AppCard(
      color: AppColors.successBg,
      borderColor: const Color(0xFFD5EDE3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.shield_outlined, size: 18, color: AppColors.success),
              SizedBox(width: 8),
              Text(
                '为什么可以离线',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: AppColors.success,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          for (final note in _notes)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: SizedBox(
                      width: 4,
                      height: 4,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: AppColors.success,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      note,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.65,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

final _headStyle = TextStyle(
  fontSize: 11,
  fontWeight: FontWeight.w700,
  color: AppColors.textSecondary,
  letterSpacing: 0.3,
);
