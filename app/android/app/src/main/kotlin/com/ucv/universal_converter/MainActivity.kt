package com.ucv.universal_converter

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.pdf.PdfRenderer
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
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
import java.io.File
import java.util.concurrent.Executors
import kotlin.math.max
import kotlin.math.min

@androidx.annotation.OptIn(UnstableApi::class)
class MainActivity : FlutterActivity() {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "universal_converter/native",
        ).setMethodCallHandler { call, result ->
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
                // Android 在 Dart 层直接生成应用文档目录内的保存路径。
                "chooseSavePath" -> result.notImplemented()
                else -> result.notImplemented()
            }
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
        worker.shutdownNow()
        super.onDestroy()
    }
}
