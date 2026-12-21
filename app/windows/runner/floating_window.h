#ifndef RUNNER_FLOATING_WINDOW_H_
#define RUNNER_FLOATING_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <memory>

class NativeTools;

/// 独立引擎浮窗（Windows）。
///
/// 一个无边框置顶小窗 + 单独的 FlutterViewController（独立 FlutterEngine /
/// isolate，入口 `quickConvertWindowMain`），与 macOS 的
/// FloatingWindowController 行为对齐：
///  - 收起时窗口 = 圆点（72×72 圆形裁剪区域），展开时由 Dart 通过几何通道
///    调整窗口尺寸与位置，并用裁剪区域（regions）只显示面板与圆点；
///  - 拖动由原生直接移动窗口，圆点可在整个桌面自由移动；
///  - 主窗口关闭后浮窗仍常驻，主窗可被隐藏 / 唤回。
class FloatingWindowController {
 public:
  static FloatingWindowController& Instance();

  void SetMainWindow(HWND window);
  HWND main_window() const { return main_window_; }

  /// 创建并显示独立浮窗（已存在则置顶）。
  void Show(const flutter::DartProject& project);
  void BringToFront();

  void RevealMainWindow();
  void HideMainWindow();
  void QuitApplication();
  bool quitting() const { return quitting_; }

  // 浮窗几何 / 拖动（由 NativeTools 通道调用）。
  flutter::EncodableMap Geometry() const;
  bool SetFrame(const flutter::EncodableMap& args);
  void BeginDrag();
  double UpdateDrag();
  void EndDrag();

 private:
  FloatingWindowController() : project_(L"data") {}
  ~FloatingWindowController() = default;

  static LRESULT CALLBACK WndProc(HWND window,
                                  UINT message,
                                  WPARAM wparam,
                                  LPARAM lparam) noexcept;
  LRESULT MessageHandler(HWND window,
                         UINT message,
                         WPARAM wparam,
                         LPARAM lparam) noexcept;

  double Scale() const;
  RECT CurrentWorkArea() const;
  bool CreateWindowAndEngine();
  void DestroyFloatingWindow();

  flutter::DartProject project_;
  std::unique_ptr<flutter::FlutterViewController> controller_;
  std::shared_ptr<NativeTools> native_tools_;
  HWND window_ = nullptr;
  HWND child_view_ = nullptr;
  HWND main_window_ = nullptr;

  bool dragging_ = false;
  POINT drag_anchor_{0, 0};
  POINT drag_origin_{0, 0};
  bool quitting_ = false;
};

#endif  // RUNNER_FLOATING_WINDOW_H_