package com.ucv.universal_converter

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.pdf.PdfRenderer
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.Presentation
import androidx.media3.transformer.AudioEncoderSettings
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.Transformer
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.chinese.ChineseTextRecognizerOptions
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.min

@androidx.annotation.OptIn(UnstableApi::class)
class MainActivity : FlutterActivity() {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private var channel: MethodChannel? = null
    private var pendingShared: List<String> = emptyList()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleIncomingIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingIntent(intent)
    }

    private fun handleIncomingIntent(intent: Intent?) {
        if (intent == null) return
        val uris = mutableListOf<Uri>()
        when (intent.action) {
            Intent.ACTION_SEND -> {
                val stream = if (android.os.Build.VERSION.SDK_INT >= 33) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
                }
                if (stream != null) uris.add(stream)
                val text = intent.getStringExtra(Intent.EXTRA_TEXT)
                if (stream == null && !text.isNullOrBlank()) {
                    val file = File(File(cacheDir, "astra-inbox").apply { mkdirs() }, "shared-${System.currentTimeMillis()}.txt")
                    file.writeText(text)
                    deliverShared(listOf(file.absolutePath))
                    return
                }
            }
            Intent.ACTION_VIEW -> intent.data?.let { uris.add(it) }
            else -> return
        }
        if (uris.isEmpty()) return
        worker.execute {
            val paths = uris.mapNotNull { copyUriToInbox(it) }
            if (paths.isNotEmpty()) {
                mainHandler.post { deliverShared(paths) }
            }
        }
    }

    private fun deliverShared(paths: List<String>) {
        val current = channel
        if (current == null) {
            pendingShared = pendingShared + paths
        } else {
            current.invokeMethod("sharedFiles", paths)
        }
    }

    private fun copyUriToInbox(uri: Uri): String? {
        return try {
            val inbox = File(cacheDir, "astra-inbox").apply { mkdirs() }
            var name = "shared-${System.currentTimeMillis()}"
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (index >= 0) {
                        cursor.getString(index)?.takeIf { it.isNotBlank() }?.let { name = it }
                    }
                }
            }
            val target = File(inbox, name.replace(Regex("[\\\\/:*?\"<>|]"), "_"))
            contentResolver.openInputStream(uri)?.use { input ->
                target.outputStream().use { output -> input.copyTo(output) }
            } ?: return null
            if (target.length() > 0) target.absolutePath else null
        } catch (error: Throwable) {
            null
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val methodChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "universal_converter/native",
        )
        channel = methodChannel
        methodChannel.setMethodCallHandler { call, result ->
            val args = call.arguments as? Map<String, Any?> ?: emptyMap()
            when (call.method) {
                "probeMedia" -> runAsync(result) { probeMedia(requiredPath(args, "path")) }
                "ocr" -> runAsync(result) {
                    recognize(
                        requiredPath(args, "path"),
                        args["language"] as? String ?: "auto",
                    )
                }
                "convertAudio" -> convertMedia(args, result, Mode.AUDIO)
                "convertVideo" -> convertMedia(args, result, Mode.VIDEO)
                "extractAudio" -> convertMedia(args, result, Mode.EXTRACT)
                "renderPdfPage" -> runAsync(result) { renderPdfPage(args) }
                "extractVideoFrames" -> runAsync(result) { extractVideoFrames(args) }
                "consumeSharedFiles" -> {
                    val files = pendingShared
                    pendingShared = emptyList()
                    result.success(files)
                }
                // Android 在 Dart 层直接生成应用文档目录内的保存路径。
                "chooseSavePath" -> result.notImplemented()
                else -> result.notImplemented()
            }
        }
    }

    private fun renderPdfPage(args: Map<String, Any?>): ByteArray {
        val data = args["data"] as? ByteArray ?: error("缺少 PDF 数据。")
        val index = (args["index"] as? Number)?.toInt() ?: 0
        val width = ((args["width"] as? Number)?.toInt() ?: 640).coerceAtLeast(64)
        val temp = File(cacheDir, "render-${System.currentTimeMillis()}.pdf")
        temp.writeBytes(data)
        try {
            val descriptor = ParcelFileDescriptor.open(temp, ParcelFileDescriptor.MODE_READ_ONLY)
            descriptor.use {
                val renderer = PdfRenderer(descriptor)
                renderer.use {
                    require(index in 0 until renderer.pageCount) { "无法读取该 PDF 页面。" }
                    renderer.openPage(index).use { page ->
                        val scale = width.toFloat() / max(page.width, 1)
                        val height = max(16, (page.height * scale).toInt())
                        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                        try {
                            bitmap.eraseColor(android.graphics.Color.WHITE)
                            page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_PRINT)
                            val stream = ByteArrayOutputStream()
                            bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)
                            return stream.toByteArray()
                        } finally {
                            bitmap.recycle()
                        }
                    }
                }
            }
        } finally {
            temp.delete()
        }
    }

    private fun extractVideoFrames(args: Map<String, Any?>): List<ByteArray> {
        val input = requiredPath(args, "input")
        val fps = ((args["fps"] as? Number)?.toDouble() ?: 12.0).coerceAtLeast(0.1)
        val maxWidth = ((args["maxWidth"] as? Number)?.toInt() ?: 480).coerceAtLeast(64)
        val maxFrames = ((args["maxFrames"] as? Number)?.toInt() ?: 120).coerceAtLeast(1)
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(input)
            val durationMs = retriever.extractMetadata(
                MediaMetadataRetriever.METADATA_KEY_DURATION,
            )?.toLongOrNull() ?: error("无法读取视频时长，文件可能已损坏。")
            require(durationMs > 0) { "无法读取视频时长，文件可能已损坏。" }
            val frames = mutableListOf<ByteArray>()
            val stepMs = (1000.0 / fps).toLong().coerceAtLeast(1L)
            var timeMs = 0L
            while (timeMs < durationMs && frames.size < maxFrames) {
                val raw = retriever.getFrameAtTime(
                    timeMs * 1000,
                    MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
                )
                if (raw != null) {
                    val scaled = if (raw.width > maxWidth) {
                        val height = (raw.height * (maxWidth.toFloat() / raw.width)).toInt().coerceAtLeast(1)
                        Bitmap.createScaledBitmap(raw, maxWidth, height, true)
                    } else {
                        raw
                    }
                    val stream = ByteArrayOutputStream()
                    scaled.compress(Bitmap.CompressFormat.PNG, 100, stream)
                    if (scaled !== raw) scaled.recycle()
                    raw.recycle()
                    frames.add(stream.toByteArray())
                }
                timeMs += stepMs
            }
            require(frames.isNotEmpty()) { "未能从视频中提取任何画面帧。" }
            frames
        } finally {
            retriever.release()
        }
    }

    private fun requiredPath(args: Map<String, Any?>, key: String): String {
        val path = args[key] as? String
        require(!path.isNullOrBlank()) { "缺少文件路径。" }
        require(File(path).isFile) { "文件不存在或无法读取。" }
        return path
    }

    private fun runAsync(
        result: MethodChannel.Result,
        block: () -> Any,
    ) {
        worker.execute {
            try {
                val value = block()
                mainHandler.post { result.success(value) }
            } catch (error: Throwable) {
                mainHandler.post {
                    result.error("native_failed", error.message ?: "本地处理失败。", null)
                }
            }
        }
    }

    private fun probeMedia(path: String): Map<String, Any> {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(path)
            val durationMs = retriever.extractMetadata(
                MediaMetadataRetriever.METADATA_KEY_DURATION,
            )?.toLongOrNull() ?: 0L
            mapOf(
                "duration" to durationMs / 1000.0,
                "hasVideo" to (retriever.extractMetadata(
                    MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO,
                ) == "yes"),
                "hasAudio" to (retriever.extractMetadata(
                    MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO,
                ) == "yes"),
                "size" to File(path).length(),
            )
        } finally {
            retriever.release()
        }
    }

    private enum class Mode { AUDIO, VIDEO, EXTRACT }

    private fun convertMedia(
        args: Map<String, Any?>,
        result: MethodChannel.Result,
        mode: Mode,
    ) {
        try {
            val input = requiredPath(args, "input")
            val output = args["output"] as? String
            require(!output.isNullOrBlank()) { "缺少输出路径。" }
            val format = args["format"] as? String ?: "m4a"
            require(mode != Mode.AUDIO || format == "m4a") {
                "Android 当前仅支持输出 M4A（AAC），不支持 $format。"
            }
            require(mode != Mode.VIDEO || output.endsWith(".mp4", true)) {
                "Android 当前仅支持输出 MP4 视频。"
            }

            val bitrate = (args["bitrate"] as? Number)?.toInt() ?: 192_000
            val audioSettings = AudioEncoderSettings.Builder()
                .setBitrate(bitrate.coerceIn(32_000, 512_000))
                .build()
            val encoderFactory = DefaultEncoderFactory.Builder(this)
                .setRequestedAudioEncoderSettings(audioSettings)
                .build()
            val builder = Transformer.Builder(this)
                .setAudioMimeType(MimeTypes.AUDIO_AAC)
                .setEncoderFactory(encoderFactory)
            if (mode == Mode.VIDEO) {
                builder.setVideoMimeType(MimeTypes.VIDEO_H264)
            }

            val itemBuilder = EditedMediaItem.Builder(
                MediaItem.fromUri(Uri.fromFile(File(input))),
            )
            if (mode != Mode.VIDEO) {
                itemBuilder.setRemoveVideo(true)
            }
            if (mode == Mode.VIDEO) {
                val height = when (args["preset"] as? String) {
                    "1080p" -> 1080
                    "720p" -> 720
                    "540p" -> 540
                    else -> 0
                }
                if (height > 0) {
                    itemBuilder.setEffects(
                        Effects(emptyList(), listOf(Presentation.createForHeight(height))),
                    )
                }
            }

            val outputFile = File(output)
            outputFile.parentFile?.mkdirs()
            if (outputFile.exists() && !outputFile.delete()) {
                error("无法覆盖现有输出文件，请更换文件名。")
            }
            val transformer = builder.addListener(object : Transformer.Listener {
                override fun onCompleted(composition: Composition, exportResult: ExportResult) {
                    if (outputFile.isFile && outputFile.length() > 0) {
                        result.success(output)
                    } else {
                        result.error("export_failed", "转换结束，但没有生成有效的输出文件。", null)
                    }
                }

                override fun onError(
                    composition: Composition,
                    exportResult: ExportResult,
                    exportException: ExportException,
                ) {
                    outputFile.delete()
                    result.error(
                        "export_failed",
                        "音视频转换失败：${exportException.errorCodeName}。请检查源文件编码是否受系统支持。",
                        exportException.localizedMessage,
                    )
                }
            }).build()
            // Transformer 的创建与启动均保持在 Android 主线程。
            transformer.start(itemBuilder.build(), output)
        } catch (error: Throwable) {
            result.error("export_failed", error.message ?: "无法启动音视频转换。", null)
        }
    }

    private fun recognize(path: String, language: String): Map<String, Any> {
        val recognizer: TextRecognizer = if (language == "en") {
            TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
        } else {
            // 中文模型同时识别拉丁字母，适用于中文与中英文混排。
            TextRecognition.getClient(ChineseTextRecognizerOptions.Builder().build())
        }
        try {
            return if (path.endsWith(".pdf", true)) {
                recognizePdf(path, recognizer)
            } else {
                val bitmap = BitmapFactory.decodeFile(path)
                    ?: error("无法读取这张图片，请换用 PNG / JPEG / WebP 等常见格式。")
                try {
                    val text = recognizeBitmap(bitmap, recognizer)
                    mapOf("text" to text, "pages" to 1)
                } finally {
                    bitmap.recycle()
                }
            }
        } finally {
            recognizer.close()
        }
    }

    private fun recognizePdf(path: String, recognizer: TextRecognizer): Map<String, Any> {
        val descriptor = ParcelFileDescriptor.open(
            File(path),
            ParcelFileDescriptor.MODE_READ_ONLY,
        )
        return descriptor.use {
            val renderer = PdfRenderer(descriptor)
            renderer.use {
                require(renderer.pageCount > 0) { "PDF 没有可识别的页面。" }
                val pieces = mutableListOf<String>()
                for (index in 0 until renderer.pageCount) {
                    renderer.openPage(index).use { page ->
                        val largest = max(page.width, page.height).coerceAtLeast(1)
                        val scale = min(2.4f, 4096f / largest)
                        val width = max(16, (page.width * scale).toInt())
                        val height = max(16, (page.height * scale).toInt())
                        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                        try {
                            bitmap.eraseColor(android.graphics.Color.WHITE)
                            page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_PRINT)
                            pieces.add(recognizeBitmap(bitmap, recognizer).trim())
                        } finally {
                            bitmap.recycle()
                        }
                    }
                }
                mapOf(
                    "text" to pieces.filter { it.isNotEmpty() }.joinToString("\n\n"),
                    "pages" to renderer.pageCount,
                )
            }
        }
    }

    private fun recognizeBitmap(bitmap: Bitmap, recognizer: TextRecognizer): String {
        val image = InputImage.fromBitmap(bitmap, 0)
        return Tasks.await(recognizer.process(image)).text
    }

    override fun onDestroy() {
        channel = null
        worker.shutdownNow()
        super.onDestroy()
    }
}
