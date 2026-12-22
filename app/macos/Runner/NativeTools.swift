import AVFoundation
import Carbon
import Cocoa
import FlutterMacOS
import ImageIO
import PDFKit
import Vision

/// 本地音视频 / OCR 能力，全部调用系统框架，不联网、不引入第三方依赖。
final class NativeTools {
  private static let channelName = "universal_converter/native"
  private static var channel: FlutterMethodChannel?
  private static var hotKeyRef: EventHotKeyRef?
  private static var hotKeyHandler: EventHandlerRef?
  private static var pendingShared: [String] = []

  /// Finder「打开方式」/ 右键服务 / 拖到 Dock 图标传入的文件。
  static func handleIncomingFiles(_ paths: [String]) {
    guard !paths.isEmpty else { return }
    if let channel = channel {
      DispatchQueue.main.async {
        channel.invokeMethod("sharedFiles", arguments: paths)
      }
    } else {
      pendingShared.append(contentsOf: paths)
    }
  }

  static func register(with controller: FlutterViewController) {
    let channel = FlutterMethodChannel(
      name: channelName,
      binaryMessenger: controller.engine.binaryMessenger
    )
    Self.channel = channel
    channel.setMethodCallHandler { call, result in
      if !NativeTools.handle(call, result: result) {
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// 处理方法通道调用（主窗口引擎与浮窗的第二引擎共用）。返回是否已处理。
  static func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) -> Bool {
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
    case "extractVideoFrames":
      extractVideoFrames(args, result: result)
    case "cursorPosition":
      cursorPosition(result: result)
    case "consumeSharedFiles":
      let files = pendingShared
      pendingShared = []
      result(files)
    case "registerGlobalHotkey":
      registerGlobalHotkey(result: result)
    case "unregisterGlobalHotkey":
      unregisterGlobalHotkeyInternal()
      result(true)
    case "chooseSavePath":
      chooseSavePath(args, result: result)
    case "revealFloatingWindow":
      FloatingWindowController.shared.bringToFront()
      result(true)
    case "decodeImage":
      decodeImage(args, result: result)
    case "compressPdf":
      compressPdf(args, result: result)
    case "encryptPdf":
      encryptPdf(args, result: result)
    case "decryptPdf":
      decryptPdf(args, result: result)
    case "renderPdfPage":
      renderPdfPage(args, result: result)
    case "pdfA3Guides":
      pdfA3Guides(args, result: result)
    default:
      return false
    }
    return true
  }

  // MARK: - 文件信息

  private static func probeMedia(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let path = args["path"] as? String else {
      result(FlutterError(code: "bad_args", message: "缺少文件路径。", details: nil))
      return
    }
    let url = URL(fileURLWithPath: path)
    guard FileManager.default.fileExists(atPath: path) else {
      result(FlutterError(code: "missing_file", message: "文件不存在。", details: nil))
      return
    }
    let asset = AVURLAsset(url: url)
    let seconds = CMTimeGetSeconds(asset.duration)
    let attributes = try? FileManager.default.attributesOfItem(atPath: path)
    let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
    result([
      "duration": seconds.isFinite && seconds > 0 ? seconds : 0,
      "hasVideo": !asset.tracks(withMediaType: .video).isEmpty,
      "hasAudio": !asset.tracks(withMediaType: .audio).isEmpty,
      "size": size,
    ])
  }

  private static func chooseSavePath(_ args: [String: Any], result: @escaping FlutterResult) {
    let fileName = args["fileName"] as? String ?? "输出文件"
    DispatchQueue.main.async {
      let panel = NSSavePanel()
      panel.title = "保存结果"
      panel.nameFieldStringValue = fileName
      panel.canCreateDirectories = true
      panel.isExtensionHidden = false
      let response = panel.runModal()
      if response == .OK, let url = panel.url {
        result(url.path)
      } else {
        result(nil)
      }
    }
  }

  // MARK: - 图片解码

  /// 使用 ImageIO 把 HEIC / AVIF 等系统可解码格式统一转成 PNG。
  private static func decodeImage(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let data = (args["data"] as? FlutterStandardTypedData)?.data else {
      result(FlutterError(code: "bad_args", message: "缺少图片数据。", details: nil))
      return
    }
    DispatchQueue.global(qos: .userInitiated).async {
      guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        DispatchQueue.main.async {
          result(
            FlutterError(
              code: "decode_failed",
              message: "系统无法解码这张图片。HEIC 需要 macOS 10.13 以上，AVIF 需要 macOS 13 以上。",
              details: nil
            )
          )
        }
        return
      }
      let output = NSMutableData()
      guard let destination = CGImageDestinationCreateWithData(
        output,
        "public.png" as CFString,
        1,
        nil
      ) else {
        DispatchQueue.main.async {
          result(FlutterError(code: "decode_failed", message: "无法创建 PNG 输出。", details: nil))
        }
        return
      }
      CGImageDestinationAddImage(destination, image, nil)
      guard CGImageDestinationFinalize(destination) else {
        DispatchQueue.main.async {
          result(FlutterError(code: "decode_failed", message: "PNG 编码失败。", details: nil))
        }
        return
      }
      DispatchQueue.main.async {
        result(FlutterStandardTypedData(bytes: output as Data))
      }
    }
  }

  // MARK: - PDF 工具箱

  private static func pdfData(_ args: [String: Any]) -> Data? {
    (args["data"] as? FlutterStandardTypedData)?.data
  }

  private static func compressPdf(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let data = pdfData(args) else {
      result(FlutterError(code: "bad_args", message: "缺少 PDF 数据。", details: nil))
      return
    }
    DispatchQueue.global(qos: .userInitiated).async {
      guard let document = PDFDocument(data: data) else {
        DispatchQueue.main.async {
          result(FlutterError(code: "pdf_failed", message: "无法打开这个 PDF，可能已损坏或受密码保护。", details: nil))
        }
        return
      }
      let options: [PDFDocumentWriteOption: Any]
      if #available(macOS 13.4, *) {
        options = [
          .saveImagesAsJPEGOption: true,
          .optimizeImagesForScreenOption: true,
        ]
      } else {
        DispatchQueue.main.async {
          result(
            FlutterError(
              code: "pdf_failed",
              message: "PDF 压缩需要 macOS 13.4 以上。",
              details: nil
            )
          )
        }
        return
      }
      guard let output = document.dataRepresentation(options: options), !output.isEmpty else {
        DispatchQueue.main.async {
          result(FlutterError(code: "pdf_failed", message: "PDF 压缩失败。", details: nil))
        }
        return
      }
      DispatchQueue.main.async {
        result(FlutterStandardTypedData(bytes: output))
      }
    }
  }

  private static func encryptPdf(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let data = pdfData(args),
          let userPassword = args["userPassword"] as? String,
          !userPassword.isEmpty else {
      result(FlutterError(code: "bad_args", message: "请设置打开密码。", details: nil))
      return
    }
    let ownerPassword = args["ownerPassword"] as? String ?? userPassword
    DispatchQueue.global(qos: .userInitiated).async {
      guard let document = PDFDocument(data: data) else {
        DispatchQueue.main.async {
          result(FlutterError(code: "pdf_failed", message: "无法打开这个 PDF。", details: nil))
        }
        return
      }
      let options: [PDFDocumentWriteOption: Any] = [
        .userPasswordOption: userPassword,
        .ownerPasswordOption: ownerPassword,
      ]
      guard let output = document.dataRepresentation(options: options), !output.isEmpty else {
        DispatchQueue.main.async {
          result(FlutterError(code: "pdf_failed", message: "PDF 加密失败，可能文件本身已加密。", details: nil))
        }
        return
      }
      DispatchQueue.main.async {
        result(FlutterStandardTypedData(bytes: output))
      }
    }
  }

  private static func decryptPdf(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let data = pdfData(args),
          let password = args["password"] as? String else {
      result(FlutterError(code: "bad_args", message: "缺少 PDF 数据或密码。", details: nil))
      return
    }
    DispatchQueue.global(qos: .userInitiated).async {
      guard let document = PDFDocument(data: data) else {
        DispatchQueue.main.async {
          result(FlutterError(code: "pdf_failed", message: "无法打开这个 PDF。", details: nil))
        }
        return
      }
      if document.isEncrypted && !document.unlock(withPassword: password) {
        DispatchQueue.main.async {
          result(FlutterError(code: "pdf_failed", message: "密码不正确，无法解密。", details: nil))
        }
        return
      }
      guard let output = document.dataRepresentation(options: [:]), !output.isEmpty else {
        DispatchQueue.main.async {
          result(FlutterError(code: "pdf_failed", message: "PDF 解密失败。", details: nil))
        }
        return
      }
      DispatchQueue.main.async {
        result(FlutterStandardTypedData(bytes: output))
      }
    }
  }

  private static func renderPdfPage(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let data = pdfData(args) else {
      result(FlutterError(code: "bad_args", message: "缺少 PDF 数据。", details: nil))
      return
    }
    let index = args["index"] as? Int ?? 0
    let width = max(args["width"] as? Int ?? 640, 64)
    DispatchQueue.global(qos: .userInitiated).async {
      guard let document = PDFDocument(data: data), let page = document.page(at: index) else {
        DispatchQueue.main.async {
          result(FlutterError(code: "pdf_failed", message: "无法读取该 PDF 页面。", details: nil))
        }
        return
      }
      let bounds = page.bounds(for: .mediaBox)
      let scale = CGFloat(width) / max(bounds.width, 1)
      let size = NSSize(width: CGFloat(width), height: max(bounds.height * scale, 16))
      let image = page.thumbnail(of: size, for: .mediaBox)
      guard let tiff = image.tiffRepresentation,
            let bitmap = NSBitmapImageRep(data: tiff),
            let png = bitmap.representation(using: .png, properties: [:]) else {
        DispatchQueue.main.async {
          result(FlutterError(code: "pdf_failed", message: "页面渲染失败。", details: nil))
        }
        return
      }
      DispatchQueue.main.async {
        result(FlutterStandardTypedData(bytes: png))
      }
    }
  }

  /// 按页面“实际渲染结果”寻找 A3 中缝与上下留白。
  ///
  /// 部分试卷的文字坐标与真实版面存在整体偏移（内容流带额外变换），直接使用
  /// 字符坐标会切到相邻分栏。这里先把页面渲染成灰度位图，再统计空白列/行，
  /// 因此结论与用户最终看到的效果一致。
  private static func pdfA3Guides(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let data = pdfData(args) else {
      result(FlutterError(code: "bad_args", message: "缺少 PDF 数据。", details: nil))
      return
    }
    DispatchQueue.global(qos: .userInitiated).async {
      guard let document = PDFDocument(data: data) else {
        DispatchQueue.main.async {
          result(FlutterError(code: "pdf_failed", message: "无法打开这个 PDF。", details: nil))
        }
        return
      }
      var guides: [Any] = []
      for index in 0..<document.pageCount {
        guard let page = document.page(at: index) else {
          guides.append(NSNull())
          continue
        }
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > bounds.height,
              let guide = analyzePageGutter(page, bounds: bounds) else {
          guides.append(NSNull())
          continue
        }
        guides.append([
          "split": Double(guide.split),
          "top": Double(guide.top),
          "bottom": Double(guide.bottom),
        ])
      }
      DispatchQueue.main.async {
        result(guides)
      }
    }
  }

  private struct PageGutter {
    let split: CGFloat
    let top: CGFloat
    let bottom: CGFloat
  }

  /// 渲染后统计空白行列，返回中缝与内容上下边界（PDF 用户单位）。
  private static func analyzePageGutter(_ page: PDFPage, bounds: CGRect) -> PageGutter? {
    let width = 1000
    let scale = CGFloat(width) / bounds.width
    let height = max(Int(bounds.height * scale), 32)
    guard let context = CGContext(
      data: nil,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: width,
      space: CGColorSpaceCreateDeviceGray(),
      bitmapInfo: CGImageAlphaInfo.none.rawValue
    ) else { return nil }

    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.scaleBy(x: scale, y: scale)
    context.translateBy(x: -bounds.minX, y: -bounds.minY)
    page.draw(with: .mediaBox, to: context)

    guard let data = context.data else { return nil }
    let pixels = data.bindMemory(to: UInt8.self, capacity: width * height)

    var columnInk = [Int](repeating: 0, count: width)
    var rowInk = [Int](repeating: 0, count: height)
    for y in 0..<height {
      let base = y * width
      for x in 0..<width where pixels[base + x] < 200 {
        columnInk[x] += 1
        rowInk[y] += 1
      }
    }

    // 中缝：页面中部最宽的连续空白列。
    let lower = Int(CGFloat(width) * 0.32)
    let upper = Int(CGFloat(width) * 0.68)
    let minRun = max(Int(CGFloat(width) * 0.004), 2)
    var bestCenter = CGFloat(width) / 2
    var bestRun = 0
    var bestDistance = CGFloat.greatestFiniteMagnitude
    var runStart = -1
    for x in lower...upper {
      if columnInk[x] == 0 {
        if runStart < 0 { runStart = x }
        let runEnd = x
        let run = runEnd - runStart + 1
        let center = CGFloat(runStart + runEnd + 1) / 2
        let distance = abs(center - CGFloat(width) / 2)
        if run >= minRun &&
            (run > bestRun || (run == bestRun && distance < bestDistance)) {
          bestCenter = center
          bestRun = run
          bestDistance = distance
        }
      } else {
        runStart = -1
      }
    }
    guard bestRun >= minRun else { return nil }

    // 上下留白：只裁真正空白且不超过 6% 页高的部分，避免裁到页眉页脚。
    let inkTolerance = max(Int(CGFloat(width) * 0.0015), 1)
    var topRows = 0
    while topRows < height && rowInk[topRows] <= inkTolerance { topRows += 1 }
    var bottomRows = 0
    while bottomRows < height && rowInk[height - 1 - bottomRows] <= inkTolerance {
      bottomRows += 1
    }
    let maxTrimPixels = Int(CGFloat(height) * 0.06)
    let topTrim = CGFloat(min(topRows, maxTrimPixels)) / scale
    let bottomTrim = CGFloat(min(bottomRows, maxTrimPixels)) / scale

    return PageGutter(
      split: CGFloat(bestCenter) / scale + bounds.minX,
      top: bounds.maxY - topTrim,
      bottom: bounds.minY + bottomTrim
    )
  }

  // MARK: - OCR

  private static func runOcr(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let path = args["path"] as? String else {
      result(FlutterError(code: "bad_args", message: "缺少文件路径。", details: nil))
      return
    }
    let language = args["language"] as? String ?? "auto"
    let url = URL(fileURLWithPath: path)
    guard FileManager.default.fileExists(atPath: path) else {
      result(FlutterError(code: "missing_file", message: "文件不存在。", details: nil))
      return
    }
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let outcome = try recognize(url: url, language: language)
        DispatchQueue.main.async {
          result(["text": outcome.text, "pages": outcome.pages])
        }
      } catch {
        DispatchQueue.main.async {
          result(
            FlutterError(
              code: "ocr_failed",
              message: error.localizedDescription,
              details: nil
            )
          )
        }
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
        let scale: CGFloat = 2.4
        let size = NSSize(
          width: max(bounds.width * scale, 16),
          height: max(bounds.height * scale, 16)
        )
        let image = page.thumbnail(of: size, for: .mediaBox)
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
          continue
        }
        let text = try recognize(cgImage: cgImage, language: language)
        pieces.append(text)
      }
      let joined = pieces
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .joined(separator: "\n\n")
      return OcrOutcome(text: joined, pages: document.pageCount)
    }

    guard let image = NSImage(contentsOf: url),
          let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
      throw NativeError("无法读取这张图片，请换用 PNG / JPEG / HEIC 等常见格式。")
    }
    let text = try recognize(cgImage: cgImage, language: language)
    return OcrOutcome(text: text, pages: 1)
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
      if #available(macOS 13.0, *) {
        request.automaticallyDetectsLanguage = true
      }
    }

    let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
    try handler.perform([request])
    let observations = request.results ?? []
    // Vision 的原点在左下角：按纵坐标从大到小、同一行内从左到右排序。
    let ordered = observations.sorted { left, right in
      let dy = left.boundingBox.midY - right.boundingBox.midY
      if abs(dy) > 0.012 { return dy > 0 }
      return left.boundingBox.minX < right.boundingBox.minX
    }
    let lines = ordered.compactMap { $0.topCandidates(1).first?.string }
    return lines.joined(separator: "\n")
  }

  // MARK: - 音频

  private static func convertAudio(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let input = args["input"] as? String,
          let output = args["output"] as? String else {
      result(FlutterError(code: "bad_args", message: "缺少输入或输出路径。", details: nil))
      return
    }
    let format = args["format"] as? String ?? "m4a"
    let bitrate = args["bitrate"] as? Int ?? 192000

    var arguments: [String] = []
    switch format {
    case "m4a":
      arguments = ["-f", "m4af", "-d", "aac", "-b", "\(bitrate)"]
    case "alac":
      arguments = ["-f", "m4af", "-d", "alac"]
    case "wav":
      arguments = ["-f", "WAVE", "-d", "LEI16"]
    case "aiff":
      arguments = ["-f", "AIFF", "-d", "BEI16"]
    case "caf":
      arguments = ["-f", "caff", "-d", "LEI16"]
    case "flac":
      arguments = ["-f", "flac", "-d", "flac"]
    default:
      result(FlutterError(code: "bad_format", message: "不支持的音频目标格式：\(format)", details: nil))
      return
    }
    arguments.append(contentsOf: [input, output])

    DispatchQueue.global(qos: .userInitiated).async {
      do {
        try removeIfExists(output)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/afconvert")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
          let data = pipe.fileHandleForReading.readDataToEndOfFile()
          let detail = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
          throw NativeError(
            detail.isEmpty
              ? "音频转换失败（afconvert 退出码 \(process.terminationStatus)）。"
              : "音频转换失败：\(detail)"
          )
        }
        DispatchQueue.main.async { result(output) }
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(code: "audio_failed", message: error.localizedDescription, details: nil))
        }
      }
    }
  }

  // MARK: - 视频

  private static func presetName(_ key: String) -> String {
    switch key {
    case "1080p": return AVAssetExportPreset1920x1080
    case "720p": return AVAssetExportPreset1280x720
    case "540p": return AVAssetExportPreset960x540
    default: return AVAssetExportPresetHighestQuality
    }
  }

  private static func convertVideo(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let input = args["input"] as? String,
          let output = args["output"] as? String else {
      result(FlutterError(code: "bad_args", message: "缺少输入或输出路径。", details: nil))
      return
    }
    let preset = presetName(args["preset"] as? String ?? "highest")

    DispatchQueue.global(qos: .userInitiated).async {
      do {
        try exportVideo(
          input: input,
          output: output,
          preset: preset,
          preferredType: output.lowercased().hasSuffix(".mov") ? .mov : .mp4
        )
        DispatchQueue.main.async { result(output) }
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(code: "video_failed", message: error.localizedDescription, details: nil))
        }
      }
    }
  }

  private static func extractAudio(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let input = args["input"] as? String,
          let output = args["output"] as? String else {
      result(FlutterError(code: "bad_args", message: "缺少输入或输出路径。", details: nil))
      return
    }
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        try exportVideo(
          input: input,
          output: output,
          preset: AVAssetExportPresetAppleM4A,
          preferredType: .m4a
        )
        DispatchQueue.main.async { result(output) }
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(code: "video_failed", message: error.localizedDescription, details: nil))
        }
      }
    }
  }

  private static func exportVideo(
    input: String,
    output: String,
    preset: String,
    preferredType: AVFileType
  ) throws {
    let asset = AVURLAsset(url: URL(fileURLWithPath: input))
    guard !asset.tracks(withMediaType: .video).isEmpty || !asset.tracks(withMediaType: .audio).isEmpty else {
      throw NativeError("这个文件里没有可导出的音视频轨道，或格式不受系统支持。")
    }
    guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
      throw NativeError("系统无法使用所选预设处理这个文件。")
    }

    let outputURL = URL(fileURLWithPath: output)
    var fileType = preferredType
    if !session.supportedFileTypes.contains(preferredType) {
      if let fallback = session.supportedFileTypes.first(where: { $0 == .mp4 || $0 == .mov || $0 == .m4a }) {
        fileType = fallback
      } else if let any = session.supportedFileTypes.first {
        fileType = any
      } else {
        throw NativeError("系统没有可用的输出封装格式。")
      }
    }

    try removeIfExists(output)
    session.outputURL = outputURL
    session.outputFileType = fileType
    session.shouldOptimizeForNetworkUse = true

    let semaphore = DispatchSemaphore(value: 0)
    session.exportAsynchronously { semaphore.signal() }
    semaphore.wait()

    switch session.status {
    case .completed:
      if !FileManager.default.fileExists(atPath: output) {
        throw NativeError("导出已结束，但没有生成输出文件。")
      }
    case .cancelled:
      throw NativeError("导出已取消。")
    default:
      let message = session.error?.localizedDescription ?? "未知错误"
      throw NativeError("音视频导出失败：\(message)")
    }
  }

  // MARK: - 视频抽帧（GIF / WebP / 帧序列）

  private static func extractVideoFrames(_ args: [String: Any], result: @escaping FlutterResult) {
    guard let input = args["input"] as? String else {
      result(FlutterError(code: "bad_args", message: "缺少输入视频路径。", details: nil))
      return
    }
    guard FileManager.default.fileExists(atPath: input) else {
      result(FlutterError(code: "missing_file", message: "视频文件不存在。", details: nil))
      return
    }
    let fps = max(args["fps"] as? Double ?? 12, 0.1)
    let maxWidth = max(args["maxWidth"] as? Int ?? 480, 64)
    let maxFrames = max(args["maxFrames"] as? Int ?? 120, 1)

    DispatchQueue.global(qos: .userInitiated).async {
      let asset = AVURLAsset(url: URL(fileURLWithPath: input))
      let duration = CMTimeGetSeconds(asset.duration)
      guard duration.isFinite && duration > 0 else {
        DispatchQueue.main.async {
          result(FlutterError(code: "video_failed", message: "无法读取视频时长，文件可能已损坏。", details: nil))
        }
        return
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
        guard let cgImage = try? generator.copyCGImage(at: value.timeValue, actualTime: &actual) else {
          continue
        }
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        if let png = bitmap.representation(using: .png, properties: [:]) {
          frames.append(FlutterStandardTypedData(bytes: png))
        }
      }
      if frames.isEmpty {
        DispatchQueue.main.async {
          result(FlutterError(code: "video_failed", message: "未能从视频中提取任何画面帧。", details: nil))
        }
        return
      }
      DispatchQueue.main.async { result(frames) }
    }
  }

  // MARK: - 鼠标位置（用于快捷转换菜单定位到光标）

  private static func cursorPosition(result: @escaping FlutterResult) {
    let screenPoint = NSEvent.mouseLocation
    guard let window = NSApp.keyWindow ?? NSApp.mainWindow,
          let contentView = window.contentView else {
      result(nil)
      return
    }
    let windowPoint = window.convertPoint(fromScreen: screenPoint)
    let viewPoint = contentView.convert(windowPoint, from: nil)
    let y = contentView.isFlipped ? viewPoint.y : contentView.bounds.height - viewPoint.y
    result(["x": viewPoint.x, "y": y])
  }

  // MARK: - 全局快捷键（⌘⇧O）

  private static func registerGlobalHotkey(result: @escaping FlutterResult) {
    unregisterGlobalHotkeyInternal()
    var eventType = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard),
      eventKind: UInt32(kEventHotKeyPressed)
    )
    let handlerStatus = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, _, _ -> OSStatus in
        DispatchQueue.main.async {
          NativeTools.channel?.invokeMethod("globalHotkey", arguments: ["shortcut": "quickConvert"])
        }
        return noErr
      },
      1,
      &eventType,
      nil,
      &hotKeyHandler
    )
    guard handlerStatus == noErr else {
      result(false)
      return
    }
    let hotKeyID = EventHotKeyID(signature: OSType(0x41535452), id: 1)
    let status = RegisterEventHotKey(
      UInt32(kVK_ANSI_O),
      UInt32(cmdKey | shiftKey),
      hotKeyID,
      GetApplicationEventTarget(),
      0,
      &hotKeyRef
    )
    if status != noErr {
      unregisterGlobalHotkeyInternal()
      result(false)
    } else {
      result(true)
    }
  }

  private static func unregisterGlobalHotkeyInternal() {
    if let ref = hotKeyRef {
      UnregisterEventHotKey(ref)
      hotKeyRef = nil
    }
    if let handler = hotKeyHandler {
      RemoveEventHandler(handler)
      hotKeyHandler = nil
    }
  }

  // MARK: - 工具

  private static func removeIfExists(_ path: String) throws {
    if FileManager.default.fileExists(atPath: path) {
      try FileManager.default.removeItem(atPath: path)
    }
  }
}

private struct NativeError: LocalizedError {
  init(_ message: String) { self.message = message }
  let message: String
  var errorDescription: String? { message }
}


