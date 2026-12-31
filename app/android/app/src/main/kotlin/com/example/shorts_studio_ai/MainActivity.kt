package com.example.shorts_studio_ai

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.widget.MediaController
import android.widget.VideoView
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileOutputStream
import java.util.zip.ZipInputStream
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    private val saveRequestCode = 4711
    private var pendingSave: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "shorts_studio/preview")
            .setMethodCallHandler { call, result ->
                if (call.method != "previewArchive" && call.method != "saveArchive") {
                    result.notImplemented()
                } else {
                    val bytes = call.arguments as? ByteArray
                    if (bytes == null || bytes.size > 100 * 1024 * 1024) {
                        result.error("INVALID_ARCHIVE", "Invalid archive", null)
                    } else {
                        thread {
                            try {
                                extractVideo(bytes)
                                runOnUiThread {
                                    try {
                                        if (call.method == "previewArchive") {
                                            startActivity(Intent(this, PreviewActivity::class.java))
                                            result.success(null)
                                        } else if (pendingSave != null) {
                                            result.error("SAVE_BUSY", "A save is already in progress", null)
                                        } else {
                                            pendingSave = result
                                            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                                                addCategory(Intent.CATEGORY_OPENABLE)
                                                type = "video/mp4"
                                                putExtra(Intent.EXTRA_TITLE, "shorts-video.mp4")
                                            }
                                            startActivityForResult(intent, saveRequestCode)
                                        }
                                    } catch (e: Exception) {
                                        pendingSave = null
                                        result.error("OPEN_FAILED", e.message, null)
                                    }
                                }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("EXTRACTION_FAILED", e.message, null) }
                            }
                        }
                    }
                }
            }
    }

    private fun extractVideo(bytes: ByteArray) {
        val output = File(cacheDir, "shorts-video.mp4")
        val partial = File(cacheDir, "shorts-video.partial")
        try {
            var found = false
            ZipInputStream(ByteArrayInputStream(bytes)).use { zip ->
                while (true) {
                    val entry = zip.nextEntry ?: break
                    if (!entry.isDirectory && entry.name.endsWith(".mp4", ignoreCase = true)) {
                        FileOutputStream(partial).use { file ->
                            val buffer = ByteArray(16384)
                            var total = 0L
                            while (true) {
                                val count = zip.read(buffer)
                                if (count < 0) break
                                total += count
                                if (total > 250L * 1024 * 1024) {
                                    throw IllegalArgumentException("Video is too large")
                                }
                                file.write(buffer, 0, count)
                            }
                        }
                        found = true
                        break
                    }
                }
            }
            if (!found) throw IllegalArgumentException("No MP4 in artifact")
            if (output.exists() && !output.delete()) throw IllegalStateException("Cannot replace preview")
            if (!partial.renameTo(output)) throw IllegalStateException("Cannot save preview")
        } finally {
            partial.delete()
        }
    }

    @Deprecated("Android activity result callback")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != saveRequestCode) return
        val result = pendingSave ?: return
        pendingSave = null
        if (resultCode != Activity.RESULT_OK) {
            result.success("cancelled")
            return
        }
        val uri = data?.data
        if (uri == null) {
            result.error("SAVE_FAILED", "No destination was selected", null)
            return
        }
        thread {
            try {
                val destination = contentResolver.openOutputStream(uri, "w")
                    ?: throw IllegalStateException("Cannot open selected destination")
                destination.use { output ->
                    File(cacheDir, "shorts-video.mp4").inputStream().use { input ->
                        input.copyTo(output)
                    }
                }
                runOnUiThread { result.success("saved") }
            } catch (e: Exception) {
                runOnUiThread { result.error("SAVE_FAILED", e.message, null) }
            }
        }
    }
}

class PreviewActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val video = VideoView(this)
        val controls = MediaController(this)
        controls.setAnchorView(video)
        video.setMediaController(controls)
        video.setVideoURI(Uri.fromFile(File(cacheDir, "shorts-video.mp4")))
        setContentView(video)
        video.start()
    }
}
