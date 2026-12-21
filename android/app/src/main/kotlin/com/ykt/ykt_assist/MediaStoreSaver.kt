package com.ykt.ykt_assist

import android.content.ContentValues
import android.content.Context
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import java.io.File

/**
 * 把导出文件写进系统公共目录（相册 / 下载），这样相册和文件管理器都能看到。
 * Android 10+ 走 MediaStore（不需要存储权限）；更老的系统写公共目录并通知扫描。
 */
data class SavedFile(val path: String, val uri: String?)

object MediaStoreSaver {
    private const val ALBUM = "雨课堂助手"

    /** 返回给用户看的相对路径，例如 Pictures/雨课堂助手/xxx.jpg */
    fun saveImage(context: Context, bytes: ByteArray, name: String, mime: String): String =
        save(context, bytes, name, mime, true).path

    fun saveFile(context: Context, bytes: ByteArray, name: String, mime: String): String =
        save(context, bytes, name, mime, false).path

    /** 保存安装包，同时给安装器返回 content URI。 */
    fun saveApk(context: Context, bytes: ByteArray, name: String, mime: String): SavedFile =
        save(context, bytes, name, mime, false)

    private fun save(
        context: Context,
        bytes: ByteArray,
        name: String,
        mime: String,
        image: Boolean,
    ): SavedFile {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            return saveScoped(context, bytes, name, mime, image)
        }
        return saveLegacy(context, bytes, name, mime, image)
    }

    private fun saveScoped(
        context: Context,
        bytes: ByteArray,
        name: String,
        mime: String,
        image: Boolean,
    ): SavedFile {
        val relativeDir = (if (image) Environment.DIRECTORY_PICTURES else Environment.DIRECTORY_DOWNLOADS) +
            "/" + ALBUM
        val collection = if (image) {
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        } else {
            MediaStore.Downloads.EXTERNAL_CONTENT_URI
        }
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, name)
            put(MediaStore.MediaColumns.MIME_TYPE, mime)
            put(MediaStore.MediaColumns.RELATIVE_PATH, relativeDir)
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val resolver = context.contentResolver
        val uri = resolver.insert(collection, values)
            ?: throw IllegalStateException("系统媒体库创建条目失败")
        try {
            resolver.openOutputStream(uri)?.use { it.write(bytes) }
                ?: throw IllegalStateException("无法打开输出流")
            val done = ContentValues().apply {
                put(MediaStore.MediaColumns.IS_PENDING, 0)
            }
            resolver.update(uri, done, null, null)
        } catch (e: Exception) {
            try {
                resolver.delete(uri, null, null)
            } catch (_: Exception) {
            }
            throw e
        }
        return SavedFile("$relativeDir/$name", uri.toString())
    }

    private fun saveLegacy(
        context: Context,
        bytes: ByteArray,
        name: String,
        mime: String,
        image: Boolean,
    ): SavedFile {
        val base = if (image) {
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES)
        } else {
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        }
        val dir = File(base, ALBUM)
        if (!dir.exists() && !dir.mkdirs()) {
            throw IllegalStateException("无法创建目录 ${dir.absolutePath}")
        }
        val file = File(dir, name)
        file.writeBytes(bytes)
        // 让相册/文件管理器立刻看到新文件
        MediaScannerConnection.scanFile(context, arrayOf(file.absolutePath), arrayOf(mime), null)
        return SavedFile(file.absolutePath, null)
    }
}
