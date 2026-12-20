package com.lirvelo.app

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.OpenableColumns
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.URI
import java.util.concurrent.Executors

internal data class AudioDocument(val name: String, val mime: String?, val mediaPath: String? = null)

internal object ExternalAudioRequest {
    private val extensions = setOf("mp3", "flac", "aac", "m4a", "ogg", "opus", "wav", "aiff", "wv")

    fun parse(
        action: String?, raw: String?, mime: String?,
        file: (String) -> String?,
        document: (String) -> AudioDocument?
    ): Map<String, String>? {
        if (action != Intent.ACTION_VIEW || raw.isNullOrBlank() || raw.length > 8192) return null
        if (mime != null && !mime.startsWith("audio/", ignoreCase = true)) return null
        val uri = runCatching { URI(raw) }.getOrNull() ?: return null
        val path = uri.path ?: return null
        if (!path.startsWith('/') || path.length < 2 || path.any { it.isISOControl() } ||
            path.split('/').any { it == ".." } || uri.fragment != null) return null
        val source: String
        val info: AudioDocument
        when (uri.scheme) {
            "file" -> {
                if (uri.authority != null || uri.query != null) return null
                source = file(path) ?: return null
                info = AudioDocument(File(source).name, mime)
            }
            "content" -> {
                if (uri.rawAuthority.isNullOrBlank() || !uri.rawAuthority.matches(Regex("[A-Za-z0-9._-]+"))) return null
                if (path.substringAfterLast('.', "").lowercase() in setOf("m3u", "m3u8", "mpd")) return null
                source = raw
                info = document(raw) ?: return null
            }
            else -> return null
        }
        if (info.mime != null && !info.mime.startsWith("audio/", ignoreCase = true)) return null
        val name = info.name.trim()
        if (name.isEmpty() || name.length > 512 || name.any { it.isISOControl() || it == '/' || it == '\\' }) return null
        if ('.' in name || uri.scheme == "file") {
            if (name.substringAfterLast('.', "").lowercase() !in extensions) return null
        } else if (info.mime == null) return null
        return buildMap {
            put("source", source)
            put("name", name)
            info.mediaPath?.let { put("mediaPath", it) }
        }
    }
}

// Native retains the request until Dart drains it, including headless-engine attachment.
internal class AudioInbox {
    private var pending: Map<String, String>? = null
    fun offer(request: Map<String, String>) { pending = request }
    fun take(): Map<String, String>? = pending.also { pending = null }
}

internal class ExternalAudio(private val context: Context) {
    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val inbox = AudioInbox()
    private var channel: MethodChannel? = null

    fun attach(channel: MethodChannel) {
        this.channel = channel
        channel.setMethodCallHandler { call, result ->
            if (call.method == "take") result.success(inbox.take()) else result.notImplemented()
        }
    }

    fun accept(intent: Intent?) {
        if (worker.isShutdown || intent?.action != Intent.ACTION_VIEW) return
        val raw = intent.dataString
        val mime = intent.type
        intent.data = null
        worker.execute {
            val request = runCatching {
                ExternalAudioRequest.parse(Intent.ACTION_VIEW, raw, mime, ::publicFile, ::describe)
            }.getOrNull() ?: return@execute
            main.post {
                inbox.offer(request)
                channel?.invokeMethod("available", null)
            }
        }
    }

    fun detach(owned: Boolean) {
        if (owned) channel?.setMethodCallHandler(null)
        channel = null
    }

    fun close() { worker.shutdownNow() }

    private fun publicFile(path: String): String? {
        val file = File(path).canonicalFile
        if (!file.path.startsWith("/storage/") || "/Android/data/" in file.path ||
            !file.isFile || !file.canRead()) return null
        return file.path
    }

    @Suppress("DEPRECATION")
    private fun describe(raw: String): AudioDocument? {
        val uri = Uri.parse(raw)
        val resolver = context.contentResolver
        val type = resolver.getType(uri)
        val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        } ?: uri.lastPathSegment ?: return null
        val path = if (uri.authority == MediaStore.AUTHORITY) runCatching {
            resolver.query(uri, arrayOf(MediaStore.MediaColumns.DATA), null, null, null)?.use {
                if (it.moveToFirst()) it.getString(0)?.let(::publicFile) else null
            }
        }.getOrNull() else null
        return AudioDocument(name, type, path)
    }
}
