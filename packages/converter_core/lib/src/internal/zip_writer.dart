import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// 将若干 XML 文本打包为 ZIP（Office 容器）。内容均很小，直接内存处理。
Uint8List buildZip(Map<String, String> textFiles) {
  return buildZipFiles({
    for (final entry in textFiles.entries) entry.key: utf8.encode(entry.value),
  });
}

/// 将文本与二进制文件（如图片）一起打包为 ZIP。
Uint8List buildZipFiles(Map<String, List<int>> files) {
  final archive = Archive();
  files.forEach((name, content) {
    archive.addFile(ArchiveFile.bytes(name, content));
  });
  return Uint8List.fromList(ZipEncoder().encode(archive));
}
