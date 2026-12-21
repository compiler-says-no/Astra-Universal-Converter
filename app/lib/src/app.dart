import 'package:flutter/material.dart';

import 'controller/converter_controller.dart';
import 'pages/capabilities_page.dart';
import 'pages/encoding_page.dart';
import 'pages/home_page.dart';
import 'pages/media_page.dart';
import 'pages/pdf_tools_page.dart';
import 'services/conversion_service.dart';
import 'theme.dart';
import 'widgets/quick_convert_overlay.dart';

class UniversalConverterApp extends StatefulWidget {
  const UniversalConverterApp({super.key});

  @override
  State<UniversalConverterApp> createState() => _UniversalConverterAppState();
}

class _UniversalConverterAppState extends State<UniversalConverterApp>
    with WidgetsBindingObserver {
  Brightness _brightness = Brightness.light;
  final _controller = ConverterController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _brightness = WidgetsBinding.instance.platformDispatcher.platformBrightness;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() {
    final brightness =
        WidgetsBinding.instance.platformDispatcher.platformBrightness;
    if (brightness != _brightness && mounted) {
      setState(() => _brightness = brightness);
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Astra Universal Converter',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(Brightness.light),
      darkTheme: buildAppTheme(Brightness.dark),
      themeMode: ThemeMode.system,
      builder: (context, child) {
        AppColors.apply(Theme.of(context).brightness);
        return child ?? const SizedBox.shrink();
      },
      home: AppShell(key: ValueKey(_brightness), controller: _controller),
    );
  }
}

class AppShell extends StatefulWidget {
  const AppShell({super.key, required this.controller});

  final ConverterController controller;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  ConverterController get _controller => widget.controller;
  int _index = 0;
  bool _wide = true;
  bool _hotkeyRegistered = false;

  @override
  void initState() {
    super.initState();
    _controller.loadHistory();
    _initNativeIntegrations();
  }

  Future<void> _initNativeIntegrations() async {
    // 移动端：接收系统“用 Astra 打开/分享”传入的文件。
    ConversionService.registerSharedFilesHandler((paths) {
      if (!mounted || paths.isEmpty) return;
      _controller.acceptPaths(paths);
      setState(() => _index = 0);
    });
    final initial = await ConversionService.consumeSharedFiles();
    if (initial.isNotEmpty && mounted) {
      _controller.acceptPaths(initial);
      setState(() => _index = 0);
    }

    // 桌面端：全局快捷键不再唤起主窗内弹层，而是把独立浮窗唤到前台。
    ConversionService.registerHotkeyHandler(() {
      ConversionService.revealFloatingWindow();
    });
    final ok = await ConversionService.registerGlobalHotkey();
    if (mounted) setState(() => _hotkeyRegistered = ok);
  }

  /// 桌面端：唤起独立浮窗；浮窗不可用（如移动端 / Linux）时回退主窗内弹层。
  Future<void> _openQuickConvert(BuildContext context) async {
    if (ConversionService.isDesktop) {
      final revealed = await ConversionService.revealFloatingWindow();
      if (revealed) return;
    }
    if (context.mounted) await showQuickConvertOverlay(context);
  }

  @override
  void dispose() {
    if (_hotkeyRegistered) {
      ConversionService.unregisterGlobalHotkey();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    _wide = width >= 860;

    final pages = [
      HomePage(controller: _controller),
      const PdfToolsPage(),
      const MediaPage(),
      const EncodingPage(),
      const CapabilitiesPage(),
    ];

    if (_wide) {
      return Scaffold(
        body: Row(
          children: [
            _Sidebar(
              index: _index,
              onSelect: (index) => setState(() => _index = index),
              onQuickConvert: () => _openQuickConvert(context),
            ),
            Expanded(
              child: IndexedStack(index: _index, children: pages),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        titleSpacing: 20,
        title: Row(
          children: [
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [AppColors.primary, Color(0xFF5B8CFF)],
                ),
                borderRadius: BorderRadius.circular(9),
              ),
              child: const Icon(Icons.swap_horiz_rounded, color: Colors.white, size: 19),
            ),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Astra Universal Converter',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '快捷转换',
            onPressed: () => _openQuickConvert(context),
            icon: Icon(Icons.bolt_rounded),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: Size.fromHeight(1),
          child: Divider(height: 1, color: AppColors.border),
        ),
      ),
      body: IndexedStack(index: _index, children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (index) => setState(() => _index = index),
        backgroundColor: AppColors.surface,
        indicatorColor: AppColors.primary.withValues(alpha: 0.10),
        destinations: [
          NavigationDestination(
            icon: Icon(Icons.swap_horiz_rounded),
            selectedIcon: Icon(Icons.swap_horiz_rounded, color: AppColors.primary),
            label: '转换',
          ),
          NavigationDestination(
            icon: Icon(Icons.picture_as_pdf_outlined),
            selectedIcon: Icon(Icons.picture_as_pdf_rounded, color: AppColors.primary),
            label: 'PDF 工具',
          ),
          NavigationDestination(
            icon: Icon(Icons.graphic_eq_rounded),
            selectedIcon: Icon(Icons.graphic_eq_rounded, color: AppColors.primary),
            label: '媒体',
          ),
          NavigationDestination(
            icon: Icon(Icons.text_fields_rounded),
            selectedIcon: Icon(Icons.text_fields_rounded, color: AppColors.primary),
            label: '编码',
          ),
          NavigationDestination(
            icon: Icon(Icons.fact_check_outlined),
            selectedIcon: Icon(Icons.fact_check_rounded, color: AppColors.primary),
            label: '能力说明',
          ),
        ],
      ),
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.index,
    required this.onSelect,
    required this.onQuickConvert,
  });

  final int index;
  final ValueChanged<int> onSelect;
  final VoidCallback onQuickConvert;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 248,
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border(right: BorderSide(color: AppColors.border)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 30, 24, 18),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [AppColors.primary, Color(0xFF6E97FF)],
                    ),
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.primary.withValues(alpha: 0.25),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: const Icon(Icons.swap_horiz_rounded, color: Colors.white, size: 26),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Astra',
                        style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'Universal Converter',
                        style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              children: [
                _NavItem(
                  icon: Icons.swap_horiz_rounded,
                  label: '文件转换',
                  selected: index == 0,
                  onTap: () => onSelect(0),
                ),
                const SizedBox(height: 4),
                _NavItem(
                  icon: Icons.picture_as_pdf_outlined,
                  label: 'PDF 工具',
                  selected: index == 1,
                  onTap: () => onSelect(1),
                ),
                const SizedBox(height: 4),
                _NavItem(
                  icon: Icons.graphic_eq_rounded,
                  label: '音视频 / OCR',
                  selected: index == 2,
                  onTap: () => onSelect(2),
                ),
                const SizedBox(height: 4),
                _NavItem(
                  icon: Icons.text_fields_rounded,
                  label: '文本编码',
                  selected: index == 3,
                  onTap: () => onSelect(3),
                ),
                const SizedBox(height: 4),
                _NavItem(
                  icon: Icons.fact_check_outlined,
                  label: '能力说明',
                  selected: index == 4,
                  onTap: () => onSelect(4),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: onQuickConvert,
                    icon: const Icon(Icons.bolt_rounded, size: 18),
                    label: const Text('快捷转换'),
                  ),
                ),
              ],
            ),
          ),
          const Spacer(),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppColors.background,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.lock_outline_rounded, size: 16, color: AppColors.success),
                      SizedBox(width: 6),
                      Text(
                        '全程本地完成',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                  SizedBox(height: 6),
                  Text(
                    '文件不会上传，也不调用任何在线转换服务。',
                    style: TextStyle(fontSize: 11.5, height: 1.5, color: AppColors.textSecondary),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(24, 0, 24, 20),
            child: Text(
              'v1.7.0 · macOS / Windows / Android / iOS',
              style: TextStyle(fontSize: 10.5, color: AppColors.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? AppColors.primary.withValues(alpha: 0.08) : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Icon(
                icon,
                size: 20,
                color: selected ? AppColors.primary : AppColors.textSecondary,
              ),
              const SizedBox(width: 10),
              Text(
                label,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected ? AppColors.primary : AppColors.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
