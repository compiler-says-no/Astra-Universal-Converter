import AVFoundation
import Flutter
import PDFKit
import UIKit
import Vision

/// iOS 本地音视频与 OCR：AVFoundation、Vision、PDFKit，均不联网。
final class NativeTools {
  private static var channel: FlutterMethodChannel?
  private static var pendingShared: [String] = []

  static func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "universal_converter/native",
      binaryMessenger: messenger
    )
    Self.channel = channel
    channel.setMethodCallHandler { call, result in
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "probeMedia":
        probeMedia(args, result: result)
      case "ocr":
        runOcr(args, result: result)
      case "convertAudio":
        convertAudio(args, result: result)
      case "convertVideo":
        convertVideo(args, result: result)
      case "extractAudio":
        extractAudio(args, result: result)
      case "renderPdfPage":
        renderPdfPage(args, result: result)
      case "extractVideoFrames":
        extractVideoFrames(args, result: result)
      case "consumeSharedFiles":
        let files = pendingShared
        pendingShared = []
        result(files)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// AppDelegate 收到“用 Astra 打开”的文件后调用。
  static func handleIncomingFile(_ url: URL) {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("astra-inbox", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let target = folder.appendingPathComponent(url.lastPathComponent)
    do {
      if FileManager.default.fileExists(atPath: target.path) {
        try FileManager.default.removeItem(at: target)
      }
      try FileManager.default.copyItem(at: url, to: target)
      let path = target.path
      if let channel = channel {
        DispatchQueue.main.async {
          channel.invokeMethod("sharedFiles", arguments: [path])
        }
      } else {
        pendingShared.append(path)
      }
    } catch {
      // 无法复制时忽略本次打开请求。
    }
  }

  private static func requiredPath(_ args: [String: Any], key: String) throws -> String {
    guard let path = args[key] as? String, !path.isEmpty else {
      throw NativeError("缺少文件路径。")
    }
    guard FileManager.default.fileExists(atPath: path) else {
      throw NativeError("文件不存在或无法读取。")
    }
    return path
  }

  private static func probeMedia(_ args: [String: Any], result: @escaping FlutterResult) {
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let path = try requiredPath(args, key: "path")
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        let seconds = CMTimeGetSeconds(asset.duration)
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        result([
          "duration": seconds.isFinite && seconds > 0 ? seconds : 0,
          "hasVideo": !asset.tracks(withMediaType: .video).isEmpty,
          "hasAudio": !asset.tracks(withMediaType: .audio).isEmpty,
          "size": size,
        ])
      } catch {
        result(FlutterError(code: "probe_failed", message: error.localizedDescription, details: nil))
      }
    }
  }

  // MARK: - OCR

  private static func runOcr(_ args: [String: Any], result: @escaping FlutterResult) {
    let language = args["language"] as? String ?? "auto"
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let path = try requiredPath(args, key: "path")
        let outcome = try recognize(
          url: URL(fileURLWithPath: path),
          language: language
        )
        result(["text": outcome.text, "pages": outcome.pages])
      } catch {
        result(FlutterError(code: "ocr_failed", message: error.localizedDescription, details: nil))
      }
    }
  }

  private struct OcrOutcome {
    let text: String
    let pages: Int
  }

  private static func recognize(url: URL, language: String) throws -> OcrOutcome {
    if url.pathExtension.lowercased() == "pdf" {
      guard let document = PDFDocument(url: url) else {
        throw NativeError("无法打开这个 PDF，可能已损坏或受密码保护。")
      }
      guard document.pageCount > 0 else {
        throw NativeError("PDF 没有可识别的页面。")
      }
      var pieces: [String] = []
      for index in 0..<document.pageCount {
        guard let page = document.page(at: index) else { continue }
        let bounds = page.bounds(for: .mediaBox)
        let scale = min(2.4, 4096 / max(bounds.width, bounds.height))
        let size = CGSize(
          width: max(bounds.width * scale, 16),
          height: max(bounds.height * scale, 16)
        )
        let image = page.thumbnail(of: size, for: .mediaBox)
        guard let cgImage = image.cgImage else { continue }
        pieces.append(try recognize(cgImage: cgImage, language: language))
      }
      let text = pieces
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .joined(separator: "\n\n")
      return OcrOutcome(text: text, pages: document.pageCount)
    }

    guard let image = UIImage(contentsOfFile: url.path), let cgImage = image.cgImage else {
      throw NativeError("无法读取这张图片，请换用 PNG / JPEG / HEIC 等常见格式。")
    }
    return OcrOutcome(
      text: try recognize(cgImage: cgImage, language: language),
      pages: 1
    )
  }

  private static func recognize(cgImage: CGImage, language: String) throws -> String {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    switch language {
    case "zh":
      request.recognitionLanguages = ["zh-Hans", "en-US"]
    case "en":
      request.recognitionLanguages = ["en-US"]
    default:
      request.recognitionLanguages = ["zh-Hans", "en-US"]
      if #available(iOS 16.0, *) {
        request.automaticallyDetectsLanguage = true
      }
    }
    let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
    try handler.perform([request])
    let ordered = (request.results ?? []).sorted { left, right in
      let dy = left.boundingBox.midY - right.boundingBox.midY
      if abs(dy) > 0.012 { return dy > 0 }
      return left.boundingBox.minX < right.boundingBox.minX
    }
    return ordered.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
  }

  // MARK: - PDF 渲染

  private static func renderPdfPage(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let data = (args["data"] as? FlutterStandardTypedData)?.data else {
      result(FlutterError(code: "bad_args", message: "缺少 PDF 数据。", details: nil))
      return
    }
    let index = args["index"] as? Int ?? 0
    let width = max(args["width"] as? Int ?? 640, 64)
    DispatchQueue.global(qos: .userInitiated).async {
      guard let document = PDFDocument(data: data), let page = document.page(at: index) else {
        result(FlutterError(code: "pdf_failed", message: "无法读取该 PDF 页面。", details: nil))
        return
      }
      let bounds = page.bounds(for: .mediaBox)
      let scale = CGFloat(width) / max(bounds.width, 1)
      let size = CGSize(width: CGFloat(width), height: max(bounds.height * scale, 16))
      let image = page.thumbnail(of: size, for: .mediaBox)
      guard let png = image.pngData() else {
        result(FlutterError(code: "pdf_failed", message: "页面渲染失败。", details: nil))
        return
      }
      result(FlutterStandardTypedData(bytes: png))
    }
  }

  // MARK: - 视频抽帧（GIF / WebP / 帧序列）

  private static func extractVideoFrames(_ args: [String: Any], result: @escaping FlutterResult) {
    let fps = max(args["fps"] as? Double ?? 12, 0.1)
    let maxWidth = max(args["maxWidth"] as? Int ?? 480, 64)
    let maxFrames = max(args["maxFrames"] as? Int ?? 120, 1)
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let input = try requiredPath(args, key: "input")
        let asset = AVURLAsset(url: URL(fileURLWithPath: input))
        let duration = CMTimeGetSeconds(asset.duration)
        guard duration.isFinite && duration > 0 else {
          throw NativeError("无法读取视频时长，文件可能已损坏。")
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: CGFloat(maxWidth), height: CGFloat(maxWidth))
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
        var times: [NSValue] = []
        let step = 1.0 / fps
        var t = 0.0
        while t < duration && times.count < maxFrames {
          times.append(NSValue(time: CMTime(seconds: t, preferredTimescale: 600)))
          t += step
        }
        var frames: [FlutterStandardTypedData] = []
        for value in times {
          var actual = CMTime.zero
          guard let cgImage = try? generator.copyCGImage(at: value.timeValue, actualTime: &actual),
                let png = UIImage(cgImage: cgImage).pngData() else {
            continue
          }
          frames.append(FlutterStandardTypedData(bytes: png))
        }
        guard !frames.isEmpty else {
          throw NativeError("未能从视频中提取任何画面帧。")
        }
        result(frames)
      } catch {
        result(FlutterError(code: "video_failed", message: error.localizedDescription, details: nil))
      }
    }
  }

  // MARK: - 音视频

  private static func convertAudio(_ args: [String: Any], result: @escaping FlutterResult) {
    guard (args["format"] as? String ?? "m4a") == "m4a" else {
      result(FlutterError(code: "bad_format", message: "iOS 当前仅支持输出 M4A（AAC）。", details: nil))
      return
    }
    export(args, preset: AVAssetExportPresetAppleM4A, type: .m4a, result: result)
  }

  private static func presetName(_ key: String) -> String {
    switch key {
    case "1080p": return AVAssetExportPreset1920x1080
    case "720p": return AVAssetExportPreset1280x720
    case "540p": return AVAssetExportPreset960x540
    default: return AVAssetExportPresetHighestQuality
    }
  }

  private static func convertVideo(_ args: [String: Any], result: @escaping FlutterResult) {
    let output = args["output"] as? String ?? ""
    let type: AVFileType = output.lowercased().hasSuffix(".mov") ? .mov : .mp4
    export(
      args,
      preset: presetName(args["preset"] as? String ?? "highest"),
      type: type,
      result: result
    )
  }

  private static func extractAudio(_ args: [String: Any], result: @escaping FlutterResult) {
    export(args, preset: AVAssetExportPresetAppleM4A, type: .m4a, result: result)
  }

  private static func export(
    _ args: [String: Any],
    preset: String,
    type: AVFileType,
    result: @escaping FlutterResult
  ) {
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let input = try requiredPath(args, key: "input")
        guard let output = args["output"] as? String, !output.isEmpty else {
          throw NativeError("缺少输出路径。")
        }
        let asset = AVURLAsset(url: URL(fileURLWithPath: input))
        guard !asset.tracks(withMediaType: .video).isEmpty ||
              !asset.tracks(withMediaType: .audio).isEmpty else {
          throw NativeError("文件中没有可导出的音视频轨道，或格式不受系统支持。")
        }
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
          throw NativeError("系统无法使用所选预设处理这个文件。")
        }
        guard session.supportedFileTypes.contains(type) else {
          throw NativeError("系统无法将这个文件导出为所选格式。")
        }
        let outputURL = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(
          at: outputURL.deletingLastPathComponent(),
          withIntermediateDirectories: true
        )
        if FileManager.default.fileExists(atPath: output) {
          try FileManager.default.removeItem(atPath: output)
        }
        session.outputURL = outputURL
        session.outputFileType = type
        session.shouldOptimizeForNetworkUse = true
        let semaphore = DispatchSemaphore(value: 0)
        session.exportAsynchronously { semaphore.signal() }
        semaphore.wait()
        switch session.status {
        case .completed:
          guard FileManager.default.fileExists(atPath: output) else {
            throw NativeError("导出结束，但没有生成输出文件。")
          }
          result(output)
        case .cancelled:
          throw NativeError("导出已取消。")
        default:
          throw NativeError("音视频导出失败：\(session.error?.localizedDescription ?? "未知错误")")
        }
      } catch {
        result(FlutterError(code: "export_failed", message: error.localizedDescription, details: nil))
      }
    }
  }
}

private struct NativeError: LocalizedError {
  init(_ message: String) { self.message = message }
  let message: String
  var errorDescription: String? { message }
}
