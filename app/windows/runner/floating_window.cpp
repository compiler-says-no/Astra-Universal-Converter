#include "floating_window.h"

#include <algorithm>
#include <cmath>
#include <optional>
#include <string>
#include <variant>

#include "flutter/generated_plugin_registrant.h"
#include "native_tools.h"

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;

constexpr const wchar_t kFloatingWindowClass[] = L"UCV_FLOATING_DOT_WINDOW";

const EncodableValue* FindValue(const EncodableMap& map, const char* key) {
  const auto it = map.find(EncodableValue(std::string(key)));
  return it == map.end() ? nullptr : &it->second;
}

double GetDouble(const EncodableMap& map, const char* key, double fallback) {
  const auto* value = FindValue(map, key);
  if (value == nullptr) return fallback;
  if (const auto* d = std::get_if<double>(value)) return *d;
  if (const auto* i = std::get_if<int32_t>(value)) return static_cast<double>(*i);
  if (const auto* i = std::get_if<int64_t>(value)) return static_cast<double>(*i);
  return fallback;
}

EncodableValue RectToMap(const RECT& rect, double scale) {
  const double s = scale > 0 ? scale : 1.0;
  return EncodableValue(EncodableMap{
      {EncodableValue("x"), EncodableValue(rect.left / s)},
      {EncodableValue("y"), EncodableValue(rect.top / s)},
      {EncodableValue("width"), EncodableValue((rect.right - rect.left) / s)},
      {EncodableValue("height"), EncodableValue((rect.bottom - rect.top) / s)},
  });
}

RECT WorkAreaForMonitor(HMONITOR monitor) {
  MONITORINFO info{};
  info.cbSize = sizeof(info);
  if (monitor != nullptr && GetMonitorInfoW(monitor, &info)) {
    return info.rcWork;
  }
  RECT fallback{0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN)};
  return fallback;
}

}  // namespace

FloatingWindowController& FloatingWindowController::Instance() {
  static FloatingWindowController instance;
  return instance;
}

void FloatingWindowController::SetMainWindow(HWND window) {
  main_window_ = window;
}

double FloatingWindowController::Scale() const {
  if (window_ == nullptr) return 1.0;
  const UINT dpi = GetDpiForWindow(window_);
  return dpi > 0 ? static_cast<double>(dpi) / 96.0 : 1.0;
}

RECT FloatingWindowController::CurrentWorkArea() const {
  POINT cursor{0, 0};
  GetCursorPos(&cursor);
  return WorkAreaForMonitor(MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST));
}

LRESULT CALLBACK FloatingWindowController::WndProc(HWND window,
                                                   UINT message,
                                                   WPARAM wparam,
                                                   LPARAM lparam) noexcept {
  if (message == WM_NCCREATE) {
    auto* create_struct = reinterpret_cast<CREATESTRUCT*>(lparam);
    auto* self = static_cast<FloatingWindowController*>(
        create_struct->lpCreateParams);
    SetWindowLongPtr(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
    if (self != nullptr) {
      self->window_ = window;
    }
  }
  auto* self = reinterpret_cast<FloatingWindowController*>(
      GetWindowLongPtr(window, GWLP_USERDATA));
  if (self != nullptr) {
    return self->MessageHandler(window, message, wparam, lparam);
  }
  return DefWindowProcW(window, message, wparam, lparam);
}

LRESULT FloatingWindowController::MessageHandler(HWND window,
                                                 UINT message,
                                                 WPARAM wparam,
                                                 LPARAM lparam) noexcept {
  // 先给 Flutter（含插件）处理消息的机会（输入、IME、DPI 等）。
  if (controller_ != nullptr) {
    const std::optional<LRESULT> result =
        controller_->HandleTopLevelWindowProc(window, message, wparam, lparam);
    if (result.has_value()) {
      return *result;
    }
  }
  switch (message) {
    case WM_SIZE: {
      if (child_view_ != nullptr) {
        RECT rect;
        GetClientRect(window, &rect);
        MoveWindow(child_view_, 0, 0, rect.right - rect.left,
                   rect.bottom - rect.top, TRUE);
      }
      return 0;
    }
    case WM_ACTIVATE:
      if (child_view_ != nullptr) {
        SetFocus(child_view_);
      }
      return 0;
    case WM_DESTROY:
      if (window_ == window) {
        window_ = nullptr;
      }
      return 0;
  }
  return DefWindowProcW(window, message, wparam, lparam);
}

void FloatingWindowController::Show(const flutter::DartProject& project) {
  project_ = project;
  if (window_ != nullptr) {
    BringToFront();
    return;
  }
  CreateWindowAndEngine();
}

void FloatingWindowController::BringToFront() {
  if (window_ == nullptr) {
    // 窗口被销毁后再次唤起：按保存的工程重新创建。
    CreateWindowAndEngine();
    return;
  }
  if (!IsWindowVisible(window_)) {
    ShowWindow(window_, SW_SHOWNOACTIVATE);
  }
  SetWindowPos(window_, HWND_TOPMOST, 0, 0, 0, 0,
               SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
}

bool FloatingWindowController::CreateWindowAndEngine() {
  HINSTANCE instance = GetModuleHandleW(nullptr);
  static bool class_registered = false;
  if (!class_registered) {
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.style = CS_HREDRAW | CS_VREDRAW;
    wc.lpfnWndProc = FloatingWindowController::WndProc;
    wc.hInstance = instance;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.lpszClassName = kFloatingWindowClass;
    // 不设背景刷、不设 CS_DROPSHADOW：无边框小窗不需要系统窗口阴影。
    wc.hbrBackground = nullptr;
    if (RegisterClassExW(&wc) == 0 &&
        GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
      return false;
    }
    class_registered = true;
  }

  constexpr int kInitialSize = 72;
  POINT cursor{0, 0};
  GetCursorPos(&cursor);
  const RECT work = WorkAreaForMonitor(
      MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST));
  const int initial_x = work.right - kInitialSize - 32;
  const int initial_y =
      work.top + ((work.bottom - work.top) - kInitialSize) / 2;

  HWND window = CreateWindowExW(
      WS_EX_TOPMOST | WS_EX_TOOLWINDOW, kFloatingWindowClass, L"",
      WS_POPUP, initial_x, initial_y, kInitialSize, kInitialSize, nullptr,
      nullptr, instance, this);
  if (window == nullptr) {
    return false;
  }

  flutter::DartProject floating_project = project_;
  floating_project.set_dart_entrypoint("quickConvertWindowMain");
  controller_ = std::make_unique<flutter::FlutterViewController>(
      kInitialSize, kInitialSize, floating_project);
  if (controller_->engine() == nullptr || controller_->view() == nullptr) {
    controller_.reset();
    window_ = nullptr;
    DestroyWindow(window);
    return false;
  }
  RegisterPlugins(controller_->engine());
  native_tools_ = std::make_shared<NativeTools>(
      controller_->engine()->messenger(), window);
  child_view_ = controller_->view()->GetNativeWindow();
  SetParent(child_view_, window);
  RECT client;
  GetClientRect(window, &client);
  MoveWindow(child_view_, 0, 0, client.right - client.left,
             client.bottom - client.top, TRUE);

  // 收起态：窗口就是圆点，裁剪为圆形区域（圆外区域透明且点击穿透）。
  const int diameter = kInitialSize + 1;
  HRGN region = CreateRoundRectRgn(0, 0, diameter, diameter, diameter, diameter);
  if (region != nullptr) {
    SetWindowRgn(window, region, TRUE);
  }

  controller_->engine()->SetNextFrameCallback([this]() {
    if (window_ != nullptr) {
      ShowWindow(window_, SW_SHOWNOACTIVATE);
      SetWindowPos(window_, HWND_TOPMOST, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
    }
  });
  controller_->ForceRedraw();
  return true;
}

void FloatingWindowController::DestroyFloatingWindow() {
  HWND window = window_;
  window_ = nullptr;
  child_view_ = nullptr;
  if (window != nullptr) {
    DestroyWindow(window);
  }
  native_tools_.reset();
  controller_.reset();
}

void FloatingWindowController::RevealMainWindow() {
  if (main_window_ == nullptr) return;
  if (IsIconic(main_window_)) {
    ShowWindow(main_window_, SW_RESTORE);
  } else {
    ShowWindow(main_window_, SW_SHOW);
  }
  SetForegroundWindow(main_window_);
}

void FloatingWindowController::HideMainWindow() {
  if (main_window_ != nullptr) {
    ShowWindow(main_window_, SW_HIDE);
  }
}

void FloatingWindowController::QuitApplication() {
  quitting_ = true;
  DestroyFloatingWindow();
  HWND main_window = main_window_;
  main_window_ = nullptr;
  if (main_window != nullptr) {
    DestroyWindow(main_window);
  }
  PostQuitMessage(0);
}

flutter::EncodableMap FloatingWindowController::Geometry() const {
  EncodableMap output;
  if (window_ == nullptr) return output;
  const double scale = Scale();
  RECT window_rect;
  GetWindowRect(window_, &window_rect);
  const RECT work =
      WorkAreaForMonitor(MonitorFromWindow(window_, MONITOR_DEFAULTTONEAREST));
  output[EncodableValue("window")] = RectToMap(window_rect, scale);
  output[EncodableValue("screen")] = RectToMap(work, scale);
  return output;
}

bool FloatingWindowController::SetFrame(const EncodableMap& args) {
  if (window_ == nullptr) return false;
  const double scale = Scale();
  const double x = GetDouble(args, "x", 0);
  const double y = GetDouble(args, "y", 0);
  const double width = std::max(GetDouble(args, "width", 1.0), 1.0);
  const double height = std::max(GetDouble(args, "height", 1.0), 1.0);

  const int physical_x = static_cast<int>(std::lround(x * scale));
  const int physical_y = static_cast<int>(std::lround(y * scale));
  const int physical_w = static_cast<int>(std::lround(width * scale));
  const int physical_h = static_cast<int>(std::lround(height * scale));
  SetWindowPos(window_, nullptr, physical_x, physical_y, physical_w,
               physical_h, SWP_NOZORDER | SWP_NOACTIVATE);

  // 可选裁剪区域：只显示面板与圆点，其余区域透明且点击穿透。
  const EncodableValue* regions_value = FindValue(args, "regions");
  HRGN combined = nullptr;
  if (regions_value != nullptr) {
    if (const auto* list = std::get_if<EncodableList>(regions_value)) {
      for (const auto& item : *list) {
        const auto* region_map = std::get_if<EncodableMap>(&item);
        if (region_map == nullptr) continue;
        const double rx = GetDouble(*region_map, "x", 0) * scale;
        const double ry = GetDouble(*region_map, "y", 0) * scale;
        const double rw = GetDouble(*region_map, "width", 0) * scale;
        const double rh = GetDouble(*region_map, "height", 0) * scale;
        const double radius = GetDouble(*region_map, "radius", 0) * scale;
        if (rw <= 0 || rh <= 0) continue;
        const int left = static_cast<int>(std::lround(rx));
        const int top = static_cast<int>(std::lround(ry));
        const int w = static_cast<int>(std::lround(rw));
        const int h = static_cast<int>(std::lround(rh));
        const double ellipse = std::min(radius * 2.0, static_cast<double>(std::min(w, h)));
        const int corner = static_cast<int>(std::lround(ellipse)) + 1;
        HRGN region =
            CreateRoundRectRgn(left, top, left + w + 1, top + h + 1, corner, corner);
        if (region == nullptr) continue;
        if (combined == nullptr) {
          combined = region;
        } else {
          CombineRgn(combined, combined, region, RGN_OR);
          DeleteObject(region);
        }
      }
    }
  }
  if (combined != nullptr) {
    SetWindowRgn(window_, combined, TRUE);  // 系统接管 combined 的生命周期
  } else {
    SetWindowRgn(window_, nullptr, TRUE);
  }
  return true;
}

void FloatingWindowController::BeginDrag() {
  if (window_ == nullptr) return;
  POINT cursor{0, 0};
  if (!GetCursorPos(&cursor)) return;
  RECT rect;
  if (!GetWindowRect(window_, &rect)) return;
  dragging_ = true;
  drag_anchor_ = cursor;
  drag_origin_ = {rect.left, rect.top};
}

double FloatingWindowController::UpdateDrag() {
  if (!dragging_ || window_ == nullptr) return 0;
  POINT cursor{0, 0};
  if (!GetCursorPos(&cursor)) return 0;
  const double dx = static_cast<double>(cursor.x - drag_anchor_.x);
  const double dy = static_cast<double>(cursor.y - drag_anchor_.y);
  const double distance = std::sqrt(dx * dx + dy * dy);
  // 小抖动不移窗，避免“点击”时圆点轻微漂移。
  if (distance <= 3) return distance;

  RECT rect;
  if (!GetWindowRect(window_, &rect)) return distance;
  const LONG width = rect.right - rect.left;
  const LONG height = rect.bottom - rect.top;
  const RECT work =
      WorkAreaForMonitor(MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST));
  LONG next_x = drag_origin_.x + static_cast<LONG>(std::lround(dx));
  LONG next_y = drag_origin_.y + static_cast<LONG>(std::lround(dy));
  next_x = std::max(work.left, std::min(next_x, work.right - width));
  next_y = std::max(work.top, std::min(next_y, work.bottom - height));
  SetWindowPos(window_, nullptr, next_x, next_y, 0, 0,
               SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
  return distance;
}

void FloatingWindowController::EndDrag() {
  dragging_ = false;
}