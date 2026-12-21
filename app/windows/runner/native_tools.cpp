#include "native_tools.h"

#include "floating_window.h"

#include <shobjidl.h>
#include <winrt/Windows.Data.Pdf.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Globalization.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.Editing.h>
#include <winrt/Windows.Media.MediaProperties.h>
#include <winrt/Windows.Media.Ocr.h>
#include <winrt/Windows.Media.Transcoding.h>
#include <winrt/Windows.Storage.FileProperties.h>
#include <winrt/Windows.Storage.h>
#include <winrt/Windows.Storage.Streams.h>

#include <algorithm>
#include <cctype>
#include <cstdint>
#include <exception>
#include <fstream>
#include <stdexcept>
#include <utility>
#include <vector>

namespace {

using flutter::EncodableList;
using flutter::EncodableMap;
using flutter::EncodableValue;
using winrt::Windows::Data::Pdf::PdfDocument;
using winrt::Windows::Data::Pdf::PdfPageRenderOptions;
using winrt::Windows::Foundation::IAsyncAction;
using winrt::Windows::Foundation::IAsyncOperation;
using winrt::Windows::Foundation::IPropertyValue;
using winrt::Windows::Globalization::Language;
using winrt::Windows::Graphics::Imaging::BitmapAlphaMode;
using winrt::Windows::Graphics::Imaging::BitmapDecoder;
using winrt::Windows::Graphics::Imaging::BitmapPixelFormat;
using winrt::Windows::Graphics::Imaging::SoftwareBitmap;
using winrt::Windows::Media::Editing::MediaClip;
using winrt::Windows::Media::Editing::MediaComposition;
using winrt::Windows::Media::MediaProperties::AudioEncodingQuality;
using winrt::Windows::Media::MediaProperties::MediaEncodingProfile;
using winrt::Windows::Media::MediaProperties::VideoEncodingQuality;
using winrt::Windows::Media::Ocr::OcrEngine;
using winrt::Windows::Media::Transcoding::MediaTranscoder;
using winrt::Windows::Storage::CreationCollisionOption;
using winrt::Windows::Storage::FileAccessMode;
using winrt::Windows::Storage::StorageFile;
using winrt::Windows::Storage::StorageFolder;
using winrt::Windows::Storage::Streams::InMemoryRandomAccessStream;

std::string GetString(const EncodableMap& args, const char* key) {
  const auto it = args.find(EncodableValue(key));
  if (it == args.end()) {
    throw std::invalid_argument("Missing string argument.");
  }
  const auto* value = std::get_if<std::string>(&it->second);
  if (value == nullptr || value->empty()) {
    throw std::invalid_argument("Missing string argument.");
  }
  return *value;
}

int GetInt(const EncodableMap& args, const char* key, int fallback) {
  const auto it = args.find(EncodableValue(key));
  if (it == args.end()) return fallback;
  if (const auto* value = std::get_if<int32_t>(&it->second)) return *value;
  if (const auto* value = std::get_if<int64_t>(&it->second)) {
    return static_cast<int>(*value);
  }
  if (const auto* value = std::get_if<double>(&it->second)) {
    return static_cast<int>(*value);
  }
  return fallback;
}

bool EndsWithInsensitive(const std::string& value, const std::string& suffix) {
  if (value.size() < suffix.size()) return false;
  return std::equal(suffix.rbegin(), suffix.rend(), value.rbegin(),
                    [](char left, char right) {
                      return std::tolower(static_cast<unsigned char>(left)) ==
                             std::tolower(static_cast<unsigned char>(right));
                    });
}

IAsyncOperation<StorageFile> CreateOutputFileAsync(const std::string& path) {
  const winrt::hstring wide_value = winrt::to_hstring(path);
  const std::wstring wide_path = wide_value.c_str();
  const auto separator = wide_path.find_last_of(L"\\/");
  if (separator == std::wstring::npos || separator + 1 >= wide_path.size()) {
    throw winrt::hresult_invalid_argument(L"输出路径无效。");
  }
  auto folder = co_await StorageFolder::GetFolderFromPathAsync(
      wide_path.substr(0, separator));
  auto file = co_await folder.CreateFileAsync(
      wide_path.substr(separator + 1), CreationCollisionOption::ReplaceExisting);
  co_return file;
}

OcrEngine CreateOcrEngine(const std::string& requested) {
  const Language chinese(L"zh-Hans");
  const Language english(L"en-US");
  OcrEngine engine{nullptr};
  if (requested == "zh") {
    if (!OcrEngine::IsLanguageSupported(chinese)) {
      throw winrt::hresult_invalid_argument(
          L"Windows 未安装中文 OCR 语言，请在系统设置中添加中文语言包。");
    }
    engine = OcrEngine::TryCreateFromLanguage(chinese);
  } else if (requested == "en") {
    if (!OcrEngine::IsLanguageSupported(english)) {
      throw winrt::hresult_invalid_argument(
          L"Windows 未安装英文 OCR 语言，请在系统设置中添加英文语言包。");
    }
    engine = OcrEngine::TryCreateFromLanguage(english);
  } else {
    // 中文识别器也处理拉丁字符；没有中文语言包时回退到用户首选语言。
    if (OcrEngine::IsLanguageSupported(chinese)) {
      engine = OcrEngine::TryCreateFromLanguage(chinese);
    }
    if (!engine) engine = OcrEngine::TryCreateFromUserProfileLanguages();
  }
  if (!engine) {
    throw winrt::hresult_invalid_argument(
        L"无法创建 OCR 引擎，请检查 Windows OCR 语言包。");
  }
  return engine;
}

IAsyncAction RecognizeBitmapAsync(SoftwareBitmap bitmap,
                                  const OcrEngine& engine,
                                  std::string& text) {
  const auto result = co_await engine.RecognizeAsync(bitmap);
  text = winrt::to_string(result.Text());
}

}  // namespace

NativeTools::NativeTools(flutter::BinaryMessenger* messenger, HWND owner)
    : channel_(std::make_unique<flutter::MethodChannel<EncodableValue>>(
          messenger,
          "universal_converter/native",
          &flutter::StandardMethodCodec::GetInstance())),
      owner_(owner) {
  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<EncodableValue>& call,
             std::unique_ptr<MethodResult> result) {
        HandleMethodCall(call, std::move(result));
      });
}

void NativeTools::HandleMethodCall(
    const flutter::MethodCall<EncodableValue>& call,
    std::unique_ptr<MethodResult> result) {
  if (call.method_name() == "chooseSavePath") {
    const auto* args = std::get_if<EncodableMap>(call.arguments());
    ChooseSavePath(args == nullptr ? EncodableMap{} : *args, result.get());
    return;
  }
  if (call.method_name() == "cursorPosition") {
    POINT pt;
    if (GetCursorPos(&pt) && ScreenToClient(owner_, &pt)) {
      const UINT dpi = GetDpiForWindow(owner_);
      const double scale = dpi > 0 ? static_cast<double>(dpi) / 96.0 : 1.0;
      EncodableMap position{
          {EncodableValue("x"), EncodableValue(static_cast<double>(pt.x) / scale)},
          {EncodableValue("y"), EncodableValue(static_cast<double>(pt.y) / scale)},
      };
      result->Success(EncodableValue(std::move(position)));
    } else {
      result->Success(EncodableValue());
    }
    return;
  }
  if (call.method_name() == "registerGlobalHotkey") {
    result->Success(EncodableValue(RegisterHotkey()));
    return;
  }
  if (call.method_name() == "unregisterGlobalHotkey") {
    UnregisterHotkey();
    result->Success();
    return;
  }
  // ---- 独立浮窗（Windows）：与 macOS FloatingWindowController 通道对齐 ----
  auto& floating = FloatingWindowController::Instance();
  if (call.method_name() == "setFloatingMode") {
    // 独立浮窗本身已常驻置顶，无需再切换主窗层级。
    result->Success(EncodableValue(true));
    return;
  }
  if (call.method_name() == "revealFloatingWindow") {
    floating.BringToFront();
    result->Success(EncodableValue(true));
    return;
  }
  if (call.method_name() == "revealMainWindow") {
    floating.RevealMainWindow();
    result->Success(EncodableValue(true));
    return;
  }
  if (call.method_name() == "hideMainWindow") {
    floating.HideMainWindow();
    result->Success(EncodableValue(true));
    return;
  }
  if (call.method_name() == "quitApplication") {
    result->Success();
    floating.QuitApplication();
    return;
  }
  if (call.method_name() == "floatingWindowGeometry") {
    result->Success(EncodableValue(floating.Geometry()));
    return;
  }
  if (call.method_name() == "setFloatingWindowFrame") {
    const auto* frame_args = std::get_if<EncodableMap>(call.arguments());
    result->Success(EncodableValue(
        floating.SetFrame(frame_args == nullptr ? EncodableMap{}
                                                : *frame_args)));
    return;
  }
  if (call.method_name() == "beginFloatingDrag") {
    floating.BeginDrag();
    result->Success(EncodableValue(true));
    return;
  }
  if (call.method_name() == "updateFloatingDrag") {
    result->Success(EncodableValue(floating.UpdateDrag()));
    return;
  }
  if (call.method_name() == "endFloatingDrag") {
    floating.EndDrag();
    result->Success(EncodableValue(true));
    return;
  }
  const auto* args = std::get_if<EncodableMap>(call.arguments());
  HandleAsync(call.method_name(), args == nullptr ? EncodableMap{} : *args,
              std::shared_ptr<MethodResult>(std::move(result)));
}

winrt::fire_and_forget NativeTools::HandleAsync(
    std::string method,
    EncodableMap args,
    std::shared_ptr<MethodResult> result) {
  const auto keep_alive = shared_from_this();
  (void)keep_alive;
  try {
    EncodableValue output;
    if (method == "probeMedia") {
      co_await ProbeMediaAsync(GetString(args, "path"), output);
    } else if (method == "ocr") {
      co_await RecognizeAsync(GetString(args, "path"),
                              GetString(args, "language"), output);
    } else if (method == "convertAudio" || method == "convertVideo" ||
               method == "extractAudio") {
      co_await TranscodeAsync(method, args, output);
    } else if (method == "renderPdfPage") {
      co_await RenderPdfPageAsync(args, output);
    } else if (method == "extractVideoFrames") {
      co_await ExtractVideoFramesAsync(args, output);
    } else {
      result->NotImplemented();
      co_return;
    }
    result->Success(output);
  } catch (const winrt::hresult_error& error) {
    result->Error("native_failed", winrt::to_string(error.message()));
  } catch (const std::exception& error) {
    result->Error("bad_args", error.what());
  } catch (...) {
    result->Error("native_failed", "Windows 本地处理失败。");
  }
}

IAsyncAction NativeTools::ProbeMediaAsync(const std::string& path,
                                          EncodableValue& output) {
  const auto file = co_await StorageFile::GetFileFromPathAsync(
      winrt::to_hstring(path));
  const auto basic = co_await file.GetBasicPropertiesAsync();
  const auto properties = co_await file.Properties().RetrievePropertiesAsync(
      winrt::single_threaded_vector<winrt::hstring>(
          {L"System.Media.Duration", L"System.Video.FrameWidth",
           L"System.Audio.ChannelCount"}));
  const auto get_uint64 = [&properties](const winrt::hstring& key) -> uint64_t {
    if (!properties.HasKey(key)) return 0;
    const auto value = properties.Lookup(key);
    if (!value) return 0;
    const auto property = value.try_as<IPropertyValue>();
    if (!property) return 0;
    return property.GetUInt64();
  };
  const uint64_t duration_100ns = get_uint64(L"System.Media.Duration");
  output = EncodableValue(EncodableMap{
      {EncodableValue("duration"),
       EncodableValue(static_cast<double>(duration_100ns) / 10000000.0)},
      {EncodableValue("hasVideo"),
       EncodableValue(get_uint64(L"System.Video.FrameWidth") > 0)},
      {EncodableValue("hasAudio"),
       EncodableValue(get_uint64(L"System.Audio.ChannelCount") > 0)},
      {EncodableValue("size"), EncodableValue(static_cast<int64_t>(basic.Size()))},
  });
}

IAsyncAction NativeTools::RecognizeAsync(const std::string& path,
                                         const std::string& language,
                                         EncodableValue& output) {
  const auto file = co_await StorageFile::GetFileFromPathAsync(
      winrt::to_hstring(path));
  const auto engine = CreateOcrEngine(language);
  std::string text;
  int page_count = 1;
  if (EndsWithInsensitive(path, ".pdf")) {
    const auto document = co_await PdfDocument::LoadFromFileAsync(file);
    page_count = static_cast<int>(document.PageCount());
    if (page_count == 0) {
      throw winrt::hresult_invalid_argument(L"PDF 没有可识别的页面。");
    }
    const double maximum = static_cast<double>(OcrEngine::MaxImageDimension());
    for (uint32_t index = 0; index < document.PageCount(); ++index) {
      const auto page = document.GetPage(index);
      const auto size = page.Size();
      const double largest = std::max<double>(size.Width, size.Height);
      const double scale = std::min(2.4, maximum / std::max(1.0, largest));
      PdfPageRenderOptions options;
      options.DestinationWidth(
          static_cast<uint32_t>(std::max(16.0, size.Width * scale)));
      options.DestinationHeight(
          static_cast<uint32_t>(std::max(16.0, size.Height * scale)));
      InMemoryRandomAccessStream stream;
      co_await page.RenderToStreamAsync(stream, options);
      stream.Seek(0);
      const auto decoder = co_await BitmapDecoder::CreateAsync(stream);
      const auto bitmap = co_await decoder.GetSoftwareBitmapAsync(
          BitmapPixelFormat::Bgra8, BitmapAlphaMode::Premultiplied);
      std::string page_text;
      co_await RecognizeBitmapAsync(bitmap, engine, page_text);
      if (!page_text.empty()) {
        if (!text.empty()) text += "\n\n";
        text += page_text;
      }
    }
  } else {
    const auto stream = co_await file.OpenAsync(FileAccessMode::Read);
    const auto decoder = co_await BitmapDecoder::CreateAsync(stream);
    const auto bitmap = co_await decoder.GetSoftwareBitmapAsync(
        BitmapPixelFormat::Bgra8, BitmapAlphaMode::Premultiplied);
    if (std::max(bitmap.PixelWidth(), bitmap.PixelHeight()) >
        static_cast<int>(OcrEngine::MaxImageDimension())) {
      throw winrt::hresult_invalid_argument(
          L"图片尺寸超过 Windows OCR 上限，请先缩小图片。");
    }
    co_await RecognizeBitmapAsync(bitmap, engine, text);
  }
  output = EncodableValue(EncodableMap{
      {EncodableValue("text"), EncodableValue(text)},
      {EncodableValue("pages"), EncodableValue(page_count)},
  });
}

IAsyncAction NativeTools::TranscodeAsync(const std::string& method,
                                         const EncodableMap& args,
                                         EncodableValue& output) {
  const std::string input = GetString(args, "input");
  const std::string output_path = GetString(args, "output");
  const auto source = co_await StorageFile::GetFileFromPathAsync(
      winrt::to_hstring(input));
  const auto destination = co_await CreateOutputFileAsync(output_path);
  MediaEncodingProfile profile{nullptr};
  if (method == "convertVideo") {
    if (!EndsWithInsensitive(output_path, ".mp4")) {
      throw winrt::hresult_invalid_argument(L"Windows 当前仅支持输出 MP4 视频。");
    }
    const std::string preset = GetString(args, "preset");
    VideoEncodingQuality quality = VideoEncodingQuality::Auto;
    if (preset == "1080p") {
      quality = VideoEncodingQuality::HD1080p;
    } else if (preset == "720p") {
      quality = VideoEncodingQuality::HD720p;
    } else if (preset != "highest") {
      throw winrt::hresult_invalid_argument(L"不支持的视频分辨率预设。");
    }
    profile = MediaEncodingProfile::CreateMp4(quality);
  } else {
    std::string format = "m4a";
    if (method == "convertAudio") format = GetString(args, "format");
    if (format == "m4a") {
      profile = MediaEncodingProfile::CreateM4a(AudioEncodingQuality::High);
      const int bitrate = std::clamp(GetInt(args, "bitrate", 192000), 32000,
                                     512000);
      profile.Audio().Bitrate(static_cast<uint32_t>(bitrate));
    } else if (format == "wav" && method == "convertAudio") {
      profile = MediaEncodingProfile::CreateWav(AudioEncodingQuality::High);
    } else if (format == "flac" && method == "convertAudio") {
      profile = MediaEncodingProfile::CreateFlac(AudioEncodingQuality::High);
    } else {
      throw winrt::hresult_invalid_argument(
          L"Windows 当前仅支持输出 M4A（AAC）、WAV 或 FLAC。");
    }
  }

  // 失败时删除已创建的空/半成品输出，避免在用户目录留下无效文件。
  std::exception_ptr failure;
  try {
    MediaTranscoder transcoder;
    const auto prepared = co_await transcoder.PrepareFileTranscodeAsync(
        source, destination, profile);
    if (!prepared.CanTranscode()) {
      const int reason = static_cast<int>(prepared.FailureReason());
      std::wstring message =
          L"系统无法转码这个文件，可能缺少解码器、编码不兼容或文件受 DRM 保护（原因代码 ";
      message += std::to_wstring(reason);
      message += L"）。";
      throw winrt::hresult_error(E_FAIL, winrt::hstring(message));
    }
    co_await prepared.TranscodeAsync();
    const auto properties = co_await destination.GetBasicPropertiesAsync();
    if (properties.Size() == 0) {
      throw winrt::hresult_error(E_FAIL, L"转换结束，但没有生成有效的输出文件。");
    }
  } catch (...) {
    failure = std::current_exception();
  }
  if (failure) {
    try {
      co_await destination.DeleteAsync();
    } catch (...) {
      // 删除失败不覆盖原始错误。
    }
    std::rethrow_exception(failure);
  }
  output = EncodableValue(output_path);
}

NativeTools::~NativeTools() {
  UnregisterHotkey();
}

void NativeTools::NotifyHotkey() {
  if (!channel_) return;
  EncodableMap payload{
      {EncodableValue("shortcut"), EncodableValue("quickConvert")},
  };
  channel_->InvokeMethod(
      "globalHotkey",
      std::make_unique<EncodableValue>(EncodableValue(std::move(payload))));
}

bool NativeTools::RegisterHotkey() {
  UnregisterHotkey();
  // Ctrl+Shift+O，与 macOS 的 ⌘⇧O 对应。
  hotkey_registered_ =
      RegisterHotKey(owner_, 1, MOD_CONTROL | MOD_SHIFT | MOD_NOREPEAT, 'O') !=
      FALSE;
  return hotkey_registered_;
}

void NativeTools::UnregisterHotkey() {
  if (hotkey_registered_) {
    UnregisterHotKey(owner_, 1);
    hotkey_registered_ = false;
  }
}

winrt::Windows::Foundation::IAsyncAction NativeTools::RenderPdfPageAsync(
    const EncodableMap& args,
    EncodableValue& output) {
  const auto data_it = args.find(EncodableValue("data"));
  if (data_it == args.end()) {
    throw std::invalid_argument("缺少 PDF 数据。");
  }
  const auto* bytes = std::get_if<std::vector<uint8_t>>(&data_it->second);
  if (bytes == nullptr || bytes->empty()) {
    throw std::invalid_argument("缺少 PDF 数据。");
  }
  const int index = GetInt(args, "index", 0);
  const int width = std::max(GetInt(args, "width", 640), 64);

  wchar_t temp_dir[MAX_PATH];
  const DWORD length = GetTempPathW(MAX_PATH, temp_dir);
  if (length == 0 || length >= MAX_PATH) {
    throw winrt::hresult_error(E_FAIL, L"无法获取临时目录。");
  }
  wchar_t temp_file[MAX_PATH];
  GetTempFileNameW(temp_dir, L"ast", 0, temp_file);
  const std::wstring temp_path = std::wstring(temp_file) + L".pdf";
  DeleteFileW(temp_file);
  {
    std::ofstream stream(temp_path, std::ios::binary | std::ios::trunc);
    stream.write(reinterpret_cast<const char*>(bytes->data()),
                 static_cast<std::streamsize>(bytes->size()));
  }

  try {
    const auto file =
        co_await StorageFile::GetFileFromPathAsync(winrt::hstring(temp_path));
    const auto document = co_await PdfDocument::LoadFromFileAsync(file);
    if (index < 0 || static_cast<uint32_t>(index) >= document.PageCount()) {
      throw winrt::hresult_invalid_argument(L"无法读取该 PDF 页面。");
    }
    const auto page = document.GetPage(static_cast<uint32_t>(index));
    PdfPageRenderOptions options;
    options.DestinationWidth(static_cast<uint32_t>(width));
    InMemoryRandomAccessStream stream;
    co_await page.RenderToStreamAsync(stream, options);
    stream.Seek(0);
    const uint64_t size = stream.Size();
    winrt::Windows::Storage::Streams::DataReader reader(
        stream.GetInputStreamAt(0));
    co_await reader.LoadAsync(static_cast<uint32_t>(size));
    std::vector<uint8_t> png(static_cast<size_t>(size));
    winrt::array_view<uint8_t> view(png);
        reader.ReadBytes(view);
    output = EncodableValue(std::move(png));
  } catch (...) {
    DeleteFileW(temp_path.c_str());
    throw;
  }
  DeleteFileW(temp_path.c_str());
}

winrt::Windows::Foundation::IAsyncAction NativeTools::ExtractVideoFramesAsync(
    const EncodableMap& args,
    EncodableValue& output) {
  const std::string input = GetString(args, "input");
  const int fps_int = GetInt(args, "fps", 12);
  const double fps = std::max(static_cast<double>(fps_int > 0 ? fps_int : 12), 0.1);
  const int max_width = std::max(GetInt(args, "maxWidth", 480), 64);
  const int max_frames = std::max(GetInt(args, "maxFrames", 120), 1);

  const auto file = co_await StorageFile::GetFileFromPathAsync(
      winrt::to_hstring(input));
  const auto clip = co_await MediaClip::CreateFromFileAsync(file);
  MediaComposition composition;
  composition.Clips().Append(clip);
  const int64_t duration_ticks = composition.Duration().count();
  if (duration_ticks <= 0) {
    throw winrt::hresult_invalid_argument(L"无法读取视频时长，文件可能已损坏。");
  }
  const double duration_seconds = duration_ticks / 10000000.0;
  const double step = 1.0 / fps;

  EncodableList frames;
  double time_seconds = 0.0;
  while (time_seconds < duration_seconds &&
         static_cast<int>(frames.size()) < max_frames) {
    const int64_t ticks = static_cast<int64_t>(time_seconds * 10000000.0);
    const auto stream = co_await composition.GetThumbnailAsync(
        winrt::Windows::Foundation::TimeSpan{ticks}, max_width,
        max_width, winrt::Windows::Media::Editing::VideoFramePrecision::NearestFrame);
    if (stream) {
      stream.Seek(0);
      const uint64_t size = stream.Size();
      if (size > 0) {
        winrt::Windows::Storage::Streams::DataReader reader(
            stream.GetInputStreamAt(0));
        co_await reader.LoadAsync(static_cast<uint32_t>(size));
        std::vector<uint8_t> png(static_cast<size_t>(size));
        winrt::array_view<uint8_t> view(png);
        reader.ReadBytes(view);
        frames.emplace_back(EncodableValue(std::move(png)));
      }
    }
    time_seconds += step;
  }
  if (frames.empty()) {
    throw winrt::hresult_invalid_argument(L"未能从视频中提取任何画面帧。");
  }
  output = EncodableValue(std::move(frames));
}

void NativeTools::ChooseSavePath(const EncodableMap& args, MethodResult* result) {
  try {
    const std::string file_name = GetString(args, "fileName");
    winrt::com_ptr<IFileSaveDialog> dialog;
    winrt::check_hresult(CoCreateInstance(
        CLSID_FileSaveDialog, nullptr, CLSCTX_INPROC_SERVER,
        IID_PPV_ARGS(dialog.put())));
    winrt::check_hresult(dialog->SetTitle(L"保存转换结果"));
    winrt::check_hresult(dialog->SetFileName(winrt::to_hstring(file_name).c_str()));
    winrt::check_hresult(dialog->SetOptions(FOS_OVERWRITEPROMPT | FOS_PATHMUSTEXIST));
    const COMDLG_FILTERSPEC filters[] = {
        {L"媒体文件", L"*.m4a;*.wav;*.mp4"},
        {L"所有文件", L"*.*"},
    };
    winrt::check_hresult(dialog->SetFileTypes(2, filters));
    const HRESULT show_result = dialog->Show(owner_);
    if (show_result == HRESULT_FROM_WIN32(ERROR_CANCELLED)) {
      result->Success();
      return;
    }
    winrt::check_hresult(show_result);
    winrt::com_ptr<IShellItem> item;
    winrt::check_hresult(dialog->GetResult(item.put()));
    PWSTR path = nullptr;
    winrt::check_hresult(item->GetDisplayName(SIGDN_FILESYSPATH, &path));
    const std::string utf8_path = winrt::to_string(path);
    CoTaskMemFree(path);
    result->Success(EncodableValue(utf8_path));
  } catch (const winrt::hresult_error& error) {
    result->Error("save_failed", winrt::to_string(error.message()));
  } catch (...) {
    result->Error("save_failed", "无法打开保存对话框。");
  }
}
