import '../models.dart';

/// 生成纯文本：保留阅读顺序，表格以制表符分隔，不保留任何排版样式。
class TextWriter {
  static String write(DocModel model) {
    final buffer = StringBuffer();
    for (final block in model.blocks) {
      switch (block) {
        case HeadingBlock():
          buffer.writeln(runsToPlainText(block.runs));
          buffer.writeln();
        case ParagraphBlock():
          buffer.writeln(runsToPlainText(block.runs));
          buffer.writeln();
        case ListBlock():
          for (var i = 0; i < block.items.length; i++) {
            final marker = block.ordered ? '${i + 1}. ' : '• ';
            buffer.writeln('$marker${runsToPlainText(block.items[i])}');
          }
          buffer.writeln();
        case TableBlock():
          for (final row in block.rows) {
            buffer.writeln(row.join('\t'));
          }
          buffer.writeln();
        case CodeBlock():
          buffer.writeln(block.text);
          buffer.writeln();
        case ImageBlock():
          buffer.writeln('[图片：${block.description}]');
          if (block.caption?.trim().isNotEmpty == true) {
            buffer.writeln(block.caption!.trim());
          }
          buffer.writeln();
        case MediaBlock():
          buffer.writeln('[${block.description}]');
          buffer.writeln();
        case PageBreakBlock():
          buffer.writeln();
          buffer.writeln();
        case FootnoteBlock():
          buffer.writeln('[脚注 ${block.number}] ${runsToPlainText(block.runs)}');
          buffer.writeln();
      }
    }
    return buffer.toString().trimRight() + '\n';
  }
}
