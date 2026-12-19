import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'src/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 本应用未启用 App Sandbox，需跳过 file_picker 的沙盒权限探测。
  if (Platform.isMacOS) {
    await FilePicker.skipEntitlementsChecks();
  }
  runApp(const UniversalConverterApp());
}
