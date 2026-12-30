package com.aerian.rss_reader

import android.content.ContentValues
import android.content.Intent
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "modu/images")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "saveImage" -> {
                        val bytes = call.argument<ByteArray>("bytes")
                        val name = call.argument<String>("name") ?: "image.png"
                        val mime = call.argument<String>("mime") ?: "image/png"
                        if (bytes == null) {
                            result.error("bad-args", "bytes is null", null)
                        } else {
                            try {
                                result.success(saveToGallery(bytes, name, mime))
                            } catch (e: Exception) {
                                result.error("save-failed", e.message, null)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "modu/share")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "shareText" -> {
                        val text = call.argument<String>("text").orEmpty()
                        val subject = call.argument<String>("subject").orEmpty()
                        if (text.isEmpty()) {
                            result.error("bad-args", "text is empty", null)
                            return@setMethodCallHandler
                        }
                        try {
                            val send = Intent(Intent.ACTION_SEND).apply {
                                type = "text/plain"
                                putExtra(Intent.EXTRA_TEXT, text)
                                if (subject.isNotEmpty()) {
                                    putExtra(Intent.EXTRA_SUBJECT, subject)
                                }
                            }
                            startActivity(Intent.createChooser(send, "分享文章"))
                            result.success(null)
                        } catch (e: Exception) {
                            result.error("share-failed", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /// 写进系统相册：Android 10+ 走 MediaStore，之前的版本直接写公共 Pictures
    private fun saveToGallery(bytes: ByteArray, name: String, mime: String): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, name)
                put(MediaStore.Images.Media.MIME_TYPE, mime)
                put(
                    MediaStore.Images.Media.RELATIVE_PATH,
                    Environment.DIRECTORY_PICTURES + "/墨读"
                )
                put(MediaStore.Images.Media.IS_PENDING, 1)
            }
            val resolver = contentResolver
            val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("无法在相册里创建条目")
            try {
                resolver.openOutputStream(uri)?.use { it.write(bytes) }
                    ?: throw IllegalStateException("无法写入相册")
            } catch (e: Exception) {
                resolver.delete(uri, null, null)
                throw e
            }
            values.clear()
            values.put(MediaStore.Images.Media.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            return uri.toString()
        }

        val dir = File(
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES),
            "墨读"
        )
        dir.mkdirs()
        var file = File(dir, name)
        var i = 1
        while (file.exists()) {
            val dot = name.lastIndexOf('.')
            val next = if (dot > 0) {
                name.substring(0, dot) + "-" + i + name.substring(dot)
            } else {
                name + "-" + i
            }
            file = File(dir, next)
            i++
        }
        file.writeBytes(bytes)
        return file.absolutePath
    }
}
