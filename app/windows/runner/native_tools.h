#ifndef RUNNER_NATIVE_TOOLS_H_
#define RUNNER_NATIVE_TOOLS_H_

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/method_result.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>
#include <winrt/Windows.Foundation.h>

#include <memory>
#include <string>

class NativeTools : public std::enable_shared_from_this<NativeTools> {
 public:
  NativeTools(flutter::BinaryMessenger* messenger, HWND owner);
  ~NativeTools();

  /// WM_HOTKEY 触发时通知 Dart 侧打开快捷转换。
  void NotifyHotkey();

 private:
  using EncodableMap = flutter::EncodableMap;
  using EncodableValue = flutter::EncodableValue;
  using MethodResult = flutter::MethodResult<EncodableValue>;

  void HandleMethodCall(
      const flutter::MethodCall<EncodableValue>& call,
      std::unique_ptr<MethodResult> result);
  winrt::fire_and_forget HandleAsync(std::string method,
                                     EncodableMap args,
                                     std::shared_ptr<MethodResult> result);

  winrt::Windows::Foundation::IAsyncAction ProbeMediaAsync(
      const std::string& path,
      EncodableValue& output);
  winrt::Windows::Foundation::IAsyncAction RecognizeAsync(
      const std::string& path,
      const std::string& language,
      EncodableValue& output);
  winrt::Windows::Foundation::IAsyncAction TranscodeAsync(
      const std::string& method,
      const EncodableMap& args,
      EncodableValue& output);
  winrt::Windows::Foundation::IAsyncAction RenderPdfPageAsync(
      const EncodableMap& args,
      EncodableValue& output);
  winrt::Windows::Foundation::IAsyncAction ExtractVideoFramesAsync(
      const EncodableMap& args,
      EncodableValue& output);
  void ChooseSavePath(const EncodableMap& args, MethodResult* result);
  bool RegisterHotkey();
  void UnregisterHotkey();

  std::unique_ptr<flutter::MethodChannel<EncodableValue>> channel_;
  HWND owner_;
  bool hotkey_registered_ = false;
};

#endif  // RUNNER_NATIVE_TOOLS_H_
