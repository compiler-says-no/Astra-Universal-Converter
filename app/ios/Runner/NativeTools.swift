import AVFoundation
import Flutter
import PDFKit
import UIKit
import Vision

/// iOS 本地音视频与 OCR：AVFoundation、Vision、PDFKit，均不联网。
final class NativeTools {
  static func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "universal_converter/native",
      binaryMessenger: messenger
    )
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
      default:
        result(FlutterMethodNotImplemented)
      }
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
