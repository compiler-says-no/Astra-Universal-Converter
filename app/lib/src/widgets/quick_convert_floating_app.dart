import 'package:flutter/material.dart';

import '../theme.dart';
import 'quick_convert_floating.dart';

/// 独立引擎浮窗入口（macOS 原生侧为它单独创建一个 NSWindow + FlutterEngine）。
///
/// 与主窗口不在同一引擎、同一 isolate：主窗口关闭/退出后，只要应用进程还在，
/// 这个浮窗仍然常驻。
/// 供 `lib/main.dart` 转发引用，保证浮窗入口被编译进产物。
void floatingWindowMain() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const QuickConvertFloatingApp());
}

class QuickConvertFloatingApp extends StatelessWidget {
  const QuickConvertFloatingApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Astra 快捷转换',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(Brightness.light),
      darkTheme: buildAppTheme(Brightness.dark),
      themeMode: ThemeMode.system,
      builder: (context, child) {
        AppColors.apply(Theme.of(context).brightness);
        return child ?? const SizedBox.shrink();
      },
      home: const QuickConvertFloatingWindow(),
    );
  }
}
