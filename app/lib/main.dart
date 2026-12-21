import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'src/app.dart';
import 'src/widgets/quick_convert_floating_app.dart';

/// 应用主入口。
///
/// 同时编译主窗口 isolate 与独立浮窗 isolate：Flutter 桌面端一次构建只把
/// `lib/main.dart` 作为编译入口，因此浮窗入口这里显式引用，保证其
/// `quickConvertWindowMain` 被编译进产物，供 macOS 第二个 FlutterEngine 调用。
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 本应用未启用 App Sandbox，需跳过 file_picker 的沙盒权限探测。
  if (Platform.isMacOS) {
    await FilePicker.skipEntitlementsChecks();
  }
  runApp(const UniversalConverterApp());
}

/// 独立引擎浮窗入口（macOS 原生侧为它单独创建一个 NSWindow + FlutterEngine）。
///
/// 与主窗口不在同一引擎、同一 isolate：主窗口关闭后，只要应用进程还在，
/// 这个浮窗仍然常驻。
@pragma('vm:entry-point')
void quickConvertWindowMain() => floatingWindowMain();
