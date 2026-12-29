package com.yin.svplayer

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.AudioManager
import android.media.MediaMetadataRetriever
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.storage.StorageManager
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URL
import java.nio.charset.Charset
import java.security.MessageDigest
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.zip.GZIPInputStream
import java.util.zip.Inflater
import java.util.zip.InflaterInputStream

class MainActivity : FlutterActivity() {
    private val thumbnailChannelName = "svplayer/thumbnails"
    private val storageChannelName = "svplayer/storage"
    private val deviceChannelName = "svplayer/device"
    private val scriptIoChannelName = "svplayer/scripts"
    private val requestCodePickScript = 4101
    private val requestCodeExportScript = 4102
    private var pendingPickResult: MethodChannel.Result? = null
    private var pendingExportResult: MethodChannel.Result? = null
    private var pendingExportContent: String? = null
    private val mediaExecutor: ExecutorService = Executors.newFixedThreadPool(2)
    private val networkExecutor: ExecutorService = Executors.newFixedThreadPool(3)
    private val maxHttpBodyBytes = 5 * 1024 * 1024 // 5 MB
    private val maxScriptFileBytes = 2 * 1024 * 1024 // 2 MB

    private fun runBackground(executor: ExecutorService, block: () -> Unit) {
        if (executor.isShutdown || isDestroyed) return
        try {
            executor.execute(block)
        } catch (_: Throwable) {
        }
    }

    private fun postResult(callback: () -> Unit) {
        if (isDestroyed || isFinishing) return
        runOnUiThread {
            if (!isDestroyed && !isFinishing) {
                callback()
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        MethodChannel(messenger, thumbnailChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getThumbnail" -> {
                        val path = call.argument<String>("path")
                        val maxWidth = call.argument<Int>("maxWidth") ?: 320
                        val quality = call.argument<Int>("quality") ?: 65
                        val fingerprint = call.argument<String>("fingerprint")
                        val cacheOnly = call.argument<Boolean>("cacheOnly") ?: false
                        val rawHeaders = call.argument<Map<*, *>>("headers")
                        val headers = rawHeaders
                            ?.entries
                            ?.mapNotNull { (k, v) ->
                                val key = k as? String
                                val value = v as? String
                                if (key != null && value != null) key to value else null
                            }
                            ?.toMap()
                        if (path.isNullOrBlank()) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        val isRemote = path.startsWith("http://", ignoreCase = true) ||
                            path.startsWith("https://", ignoreCase = true)
                        val executor = if (isRemote && !cacheOnly) networkExecutor else mediaExecutor
                        runBackground(executor) {
                            val bytes = loadOrExtractThumbnail(
                                path = path,
                                maxWidth = maxWidth,
                                quality = quality,
                                fingerprint = fingerprint,
                                headers = headers,
                                cacheOnly = cacheOnly,
                                isRemote = isRemote,
                            )
                            postResult {
                                result.success(bytes)
                            }
                        }
                    }

                    "saveThumbnail" -> {
                        val path = call.argument<String>("path")
                        val bytes = call.argument<ByteArray>("bytes")
                        val maxWidth = call.argument<Int>("maxWidth") ?: 320
                        val quality = call.argument<Int>("quality") ?: 65
                        val fingerprint = call.argument<String>("fingerprint")
                        if (path.isNullOrBlank() || bytes == null || bytes.isEmpty()) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        runBackground(mediaExecutor) {
                            val saved = saveThumbnailToCache(path, bytes, maxWidth, quality, fingerprint)
                            postResult {
                                result.success(saved)
                            }
                        }
                    }

                    "deleteThumbnail" -> {
                        val path = call.argument<String>("path")
                        val fingerprint = call.argument<String>("fingerprint")
                        if (!path.isNullOrBlank()) {
                            runBackground(mediaExecutor) {
                                try {
                                    thumbnailCacheFile(path, fingerprint).delete()
                                } catch (_: Throwable) {
                                }
                            }
                        }
                        result.success(null)
                    }

                    "deleteThumbnailsByPrefix" -> {
                        val prefix = call.argument<String>("prefix") ?: ""
                        val fingerprints = call.argument<List<String>>("fingerprints") ?: emptyList()
                        runBackground(mediaExecutor) {
                            deleteRemoteThumbnails(prefix, fingerprints)
                            postResult {
                                result.success(null)
                            }
                        }
                    }

                    else -> result.notImplemented()
                }
            }

        MethodChannel(messenger, storageChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getStorageRoots" -> {
                        runBackground(mediaExecutor) {
                            val roots = discoverStorageRoots()
                            postResult {
                                result.success(roots)
                            }
                        }
                    }

                    "listMediaStoreVideos" -> {
                        runBackground(mediaExecutor) {
                            val videos = queryMediaStoreVideos()
                            postResult {
                                result.success(videos)
                            }
                        }
                    }

                    "getVideoDetails" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrBlank()) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        runBackground(mediaExecutor) {
                            val details = extractVideoDetails(path)
                            postResult {
                                result.success(details)
                            }
                        }
                    }

                    "notifyMediaChanged" -> {
                        val paths = call.argument<List<String>>("paths") ?: emptyList()
                        val deletedPaths = call.argument<List<String>>("deletedPaths") ?: emptyList()
                        val appContext = applicationContext
                        runBackground(mediaExecutor) {
                            val uris = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                                try {
                                    MediaStore.getExternalVolumeNames(appContext)
                                        .map { MediaStore.Video.Media.getContentUri(it) }
                                        .ifEmpty { listOf(MediaStore.Video.Media.EXTERNAL_CONTENT_URI) }
                                } catch (_: Throwable) {
                                    listOf(MediaStore.Video.Media.EXTERNAL_CONTENT_URI)
                                }
                            } else {
                                listOf(MediaStore.Video.Media.EXTERNAL_CONTENT_URI)
                            }
                            for (deleted in deletedPaths) {
                                for (uri in uris) {
                                    try {
                                        appContext.contentResolver.delete(
                                            uri,
                                            "${MediaStore.Video.Media.DATA}=?",
                                            arrayOf(deleted),
                                        )
                                    } catch (_: Throwable) {
                                    }
                                }
                            }
                            val toScan = (paths + deletedPaths).distinct()
                            if (toScan.isNotEmpty()) {
                                try {
                                    MediaScannerConnection.scanFile(
                                        appContext,
                                        toScan.toTypedArray(),
                                        null,
                                        null,
                                    )
                                } catch (_: Throwable) {
                                }
                            }
                            postResult {
                                result.success(null)
                            }
                        }
                    }

                    else -> result.notImplemented()
                }
            }

        MethodChannel(messenger, deviceChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getVolume" -> result.success(getMediaVolume())
                    "setVolume" -> {
                        val value = call.argument<Double>("value") ?: 0.5
                        result.success(setMediaVolume(value))
                    }
                    "getBrightness" -> result.success(getWindowBrightness())
                    "setBrightness" -> {
                        val value = call.argument<Double>("value") ?: 0.5
                        result.success(setWindowBrightness(value))
                    }
                    "resetBrightness" -> {
                        resetWindowBrightness()
                        result.success(null)
                    }
                    "getBatteryInfo" -> result.success(getBatteryInfo())
                    else -> result.notImplemented()
                }
            }

        MethodChannel(messenger, scriptIoChannelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickScriptFile" -> {
                        if (pendingPickResult != null) {
                            result.error("BUSY", "File picker already open", null)
                            return@setMethodCallHandler
                        }
                        pendingPickResult = result
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "*/*"
                            putExtra(
                                Intent.EXTRA_MIME_TYPES,
                                arrayOf(
                                    "application/javascript",
                                    "text/javascript",
                                    "text/plain",
                                    "*/*",
                                ),
                            )
                        }
                        try {
                            startActivityForResult(intent, requestCodePickScript)
                        } catch (e: ActivityNotFoundException) {
                            pendingPickResult = null
                            result.error("NO_PICKER", e.message ?: "No file picker available", null)
                        }
                    }

                    "exportScriptFile" -> {
                        if (pendingExportResult != null) {
                            result.error("BUSY", "File saver already open", null)
                            return@setMethodCallHandler
                        }
                        val fileName = call.argument<String>("fileName") ?: "script.js"
                        val content = call.argument<String>("content") ?: ""
                        pendingExportResult = result
                        pendingExportContent = content
                        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            addCategory(Intent.CATEGORY_OPENABLE)
                            type = "application/javascript"
                            putExtra(Intent.EXTRA_TITLE, fileName)
                        }
                        try {
                            startActivityForResult(intent, requestCodeExportScript)
                        } catch (e: ActivityNotFoundException) {
                            pendingExportResult = null
                            pendingExportContent = null
                            result.error("NO_SAVER", e.message ?: "No document creator available", null)
                        }
                    }

                    "httpGet" -> {
                        val rawUrl = call.argument<String>("url")
                        val headers = call.argument<Map<String, String>>("headers") ?: emptyMap()
                        if (rawUrl.isNullOrBlank()) {
                            result.error("INVALID_URL", "URL is empty", null)
                            return@setMethodCallHandler
                        }
                        runBackground(networkExecutor) {
                            val response = performHttpGet(rawUrl, headers)
                            postResult {
                                result.success(response)
                            }
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)

        if (requestCode == requestCodePickScript) {
            val callback = pendingPickResult
            pendingPickResult = null
            if (callback == null) return

            val uri: Uri? = if (resultCode == Activity.RESULT_OK) data?.data else null
            if (uri == null) {
                callback.success(null)
                return
            }

            val appContext = applicationContext
            runBackground(mediaExecutor) {
                try {
                    val fileName = queryDisplayName(uri) ?: "imported.js"
                    val bytes = appContext.contentResolver.openInputStream(uri)?.use { stream ->
                        readBoundedBytes(stream, maxScriptFileBytes)
                    } ?: ByteArray(0)
                    val content = String(bytes, Charsets.UTF_8)
                    postResult {
                        callback.success(
                            mapOf(
                                "fileName" to fileName,
                                "content" to content,
                            ),
                        )
                    }
                } catch (e: Throwable) {
                    postResult {
                        callback.error("READ_FAILED", e.message ?: "Failed to read file", null)
                    }
                }
            }
            return
        }

        if (requestCode == requestCodeExportScript) {
            val callback = pendingExportResult
            val content = pendingExportContent ?: ""
            pendingExportResult = null
            pendingExportContent = null
            if (callback == null) return

            val uri: Uri? = if (resultCode == Activity.RESULT_OK) data?.data else null
            if (uri == null) {
                callback.success(false)
                return
            }

            val appContext = applicationContext
            runBackground(mediaExecutor) {
                try {
                    appContext.contentResolver.openOutputStream(uri, "wt")?.use { stream ->
                        stream.write(content.toByteArray(Charsets.UTF_8))
                    } ?: throw IllegalStateException("Cannot open output stream")
                    postResult {
                        callback.success(true)
                    }
                } catch (e: Throwable) {
                    postResult {
                        callback.error("WRITE_FAILED", e.message ?: "Failed to write file", null)
                    }
                }
            }
        }
    }

    private fun readBoundedBytes(stream: InputStream, maxBytes: Int): ByteArray {
        val out = ByteArrayOutputStream()
        val buf = ByteArray(8192)
        var total = 0
        while (true) {
            val read = stream.read(buf)
            if (read <= 0) break
            total += read
            if (total > maxBytes) {
                throw IllegalStateException("File exceeds maximum allowed size ($maxBytes bytes)")
            }
            out.write(buf, 0, read)
        }
        return out.toByteArray()
    }

    private fun inflateDeflateBytes(compressed: ByteArray, nowrap: Boolean): ByteArray {
        val inflater = Inflater(nowrap)
        return try {
            InflaterInputStream(ByteArrayInputStream(compressed), inflater).use { stream ->
                readBoundedBytes(stream, maxHttpBodyBytes)
            }
        } finally {
            inflater.end()
        }
    }

    private fun extractCharset(contentType: String?): Charset {
        if (contentType.isNullOrBlank()) return Charsets.UTF_8
        val match = Regex("charset=([^;\\s]+)", RegexOption.IGNORE_CASE).find(contentType)
        val name = match?.groupValues?.getOrNull(1)?.trim('"', '\'') ?: return Charsets.UTF_8
        return try {
            Charset.forName(name)
        } catch (_: Throwable) {
            Charsets.UTF_8
        }
    }

    private fun originKey(url: URL): String {
        val port = if (url.port != -1) url.port else url.defaultPort
        return "${url.protocol.lowercase()}://${url.host.lowercase()}:$port"
    }

    private fun performHttpGet(rawUrl: String, headers: Map<String, String>): Map<String, Any?> {
        var currentUrl = rawUrl.trim()
        var redirects = 0
        return try {
            val initialParsed = URL(currentUrl)
            val initialProtocol = initialParsed.protocol.lowercase()
            if (initialProtocol != "http" && initialProtocol != "https") {
                return mapOf("status" to 0, "finalUrl" to currentUrl, "body" to "", "error" to "Unsupported URL scheme")
            }
            val initialOrigin = originKey(initialParsed)

            while (redirects < 6) {
                val parsed = URL(currentUrl)
                val proto = parsed.protocol.lowercase()
                if (proto != "http" && proto != "https") {
                    return mapOf("status" to 0, "finalUrl" to currentUrl, "body" to "", "error" to "Unsupported redirect scheme")
                }
                val sameOrigin = originKey(parsed) == initialOrigin
                val conn = (parsed.openConnection() as HttpURLConnection)
                try {
                    conn.requestMethod = "GET"
                    conn.connectTimeout = 12000
                    conn.readTimeout = 20000
                    conn.instanceFollowRedirects = false
                    conn.setRequestProperty(
                        "User-Agent",
                        "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36",
                    )
                    conn.setRequestProperty("Accept-Encoding", "gzip, deflate")
                    for ((k, v) in headers) {
                        val lower = k.lowercase()
                        if (!sameOrigin && (lower == "authorization" || lower == "cookie")) {
                            continue
                        }
                        conn.setRequestProperty(k, v)
                    }

                    val code = conn.responseCode
                    if (code in listOf(301, 302, 303, 307, 308)) {
                        val loc = conn.getHeaderField("Location")
                        if (loc.isNullOrBlank()) {
                            return mapOf("status" to code, "finalUrl" to currentUrl, "body" to "", "error" to "Empty redirect")
                        }
                        currentUrl = URL(parsed, loc).toString()
                        redirects++
                        continue
                    }

                    val rawStream = if (code in 200..299) conn.inputStream else conn.errorStream
                    val encoding = conn.contentEncoding?.lowercase() ?: ""
                    val charset = extractCharset(conn.contentType)
                    val body = if (rawStream != null) {
                        val bytes = when {
                            encoding.contains("gzip") -> {
                                GZIPInputStream(rawStream).use { readBoundedBytes(it, maxHttpBodyBytes) }
                            }
                            encoding.contains("deflate") -> {
                                val compressed = rawStream.use { readBoundedBytes(it, maxHttpBodyBytes) }
                                try {
                                    // Standard RFC 1950 zlib-wrapped deflate.
                                    inflateDeflateBytes(compressed, false)
                                } catch (_: java.util.zip.ZipException) {
                                    // Bilibili danmaku APIs send raw RFC 1951 deflate without zlib header.
                                    inflateDeflateBytes(compressed, true)
                                }
                            }
                            else -> rawStream.use { readBoundedBytes(it, maxHttpBodyBytes) }
                        }
                        String(bytes, charset)
                    } else {
                        ""
                    }
                    val finalUrl = conn.url?.toString() ?: currentUrl
                    return mapOf(
                        "status" to code,
                        "finalUrl" to finalUrl,
                        "body" to body,
                        "error" to null,
                    )
                } finally {
                    conn.disconnect()
                }
            }
            mapOf("status" to 0, "finalUrl" to currentUrl, "body" to "", "error" to "Too many redirects")
        } catch (e: Throwable) {
            mapOf("status" to 0, "finalUrl" to currentUrl, "body" to "", "error" to (e.message ?: "Request failed"))
        }
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (idx >= 0) cursor.getString(idx) else null
                    } else {
                        null
                    }
                }
        } catch (_: Throwable) {
            null
        }
    }

    private fun getMediaVolume(): Double {
        return try {
            val am = getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return 0.5
            val max = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
            val current = am.getStreamVolume(AudioManager.STREAM_MUSIC)
            current.toDouble() / max.toDouble()
        } catch (_: Throwable) {
            0.5
        }
    }

    private fun setMediaVolume(normalized: Double): Double {
        if (!normalized.isFinite()) return getMediaVolume()
        return try {
            val am = getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return 0.5
            val clamped = normalized.coerceIn(0.0, 1.0)
            val max = am.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
            val target = Math.round(clamped * max).toInt().coerceIn(0, max)
            am.setStreamVolume(AudioManager.STREAM_MUSIC, target, 0)
            target.toDouble() / max.toDouble()
        } catch (_: Throwable) {
            normalized.coerceIn(0.0, 1.0)
        }
    }

    private fun getWindowBrightness(): Double {
        return try {
            val current = window.attributes.screenBrightness
            if (current in 0f..1f) {
                current.toDouble()
            } else {
                val sys = Settings.System.getInt(
                    contentResolver,
                    Settings.System.SCREEN_BRIGHTNESS,
                    128,
                )
                (sys.toDouble() / 255.0).coerceIn(0.01, 1.0)
            }
        } catch (_: Throwable) {
            0.5
        }
    }

    private fun setWindowBrightness(normalized: Double): Double {
        if (!normalized.isFinite()) return getWindowBrightness()
        val clamped = normalized.coerceIn(0.01, 1.0)
        try {
            val attrs = window.attributes
            attrs.screenBrightness = clamped.toFloat()
            window.attributes = attrs
        } catch (_: Throwable) {
        }
        return clamped
    }

    private fun resetWindowBrightness() {
        try {
            val attrs = window.attributes
            attrs.screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
            window.attributes = attrs
        } catch (_: Throwable) {
        }
    }

    private fun getBatteryInfo(): Map<String, Any> {
        return try {
            val intent = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            val level = intent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
            val scale = intent?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
            val status = intent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
            val percent = if (level >= 0 && scale > 0) {
                ((level * 100f) / scale).toInt().coerceIn(0, 100)
            } else {
                -1
            }
            val isCharging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
                status == BatteryManager.BATTERY_STATUS_FULL
            mapOf(
                "level" to percent,
                "isCharging" to isCharging,
            )
        } catch (_: Throwable) {
            mapOf(
                "level" to -1,
                "isCharging" to false,
            )
        }
    }

    private fun discoverStorageRoots(): List<Map<String, Any>> {
        val discovered = LinkedHashMap<String, Map<String, Any>>()

        fun addRoot(rawPath: String?, label: String, isRemovable: Boolean) {
            if (rawPath.isNullOrBlank()) return
            val cleaned = rawPath.trimEnd('/')
            if (cleaned.isEmpty() || discovered.containsKey(cleaned)) return
            val dir = File(cleaned)
            val exists = try {
                dir.exists()
            } catch (_: Throwable) {
                false
            }
            if (!exists) return
            val canList = try {
                dir.list() != null
            } catch (_: Throwable) {
                false
            }
            discovered[cleaned] = mapOf(
                "path" to cleaned,
                "label" to label,
                "isRemovable" to isRemovable,
                "canList" to canList,
            )
        }

        // 1. Official StorageManager API (discovers internal, SD cards, USB OTG).
        try {
            val sm = getSystemService(Context.STORAGE_SERVICE) as? StorageManager
            if (sm != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                for (volume in sm.storageVolumes) {
                    val label = try {
                        volume.getDescription(this) ?: "Storage"
                    } catch (_: Throwable) {
                        "Storage"
                    }
                    val path = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        volume.directory?.absolutePath
                    } else {
                        try {
                            val method = volume.javaClass.getMethod("getPath")
                            method.invoke(volume) as? String
                        } catch (_: Throwable) {
                            null
                        }
                    }
                    addRoot(path, label, volume.isRemovable)
                }
            }
        } catch (_: Throwable) {
        }

        // 2. Fallback via getExternalFilesDirs(null), stripping /Android/data/...
        try {
            val dirs = getExternalFilesDirs(null)
            for ((index, appDir) in dirs.withIndex()) {
                if (appDir == null) continue
                val full = appDir.absolutePath
                val markerIndex = full.indexOf("/Android/")
                if (markerIndex <= 0) continue
                val rootPath = full.substring(0, markerIndex)
                val isRemovable = index > 0 && !rootPath.contains("/emulated/")
                val label = if (isRemovable) {
                    "SD Card (${File(rootPath).name})"
                } else {
                    "Internal Storage"
                }
                addRoot(rootPath, label, isRemovable)
            }
        } catch (_: Throwable) {
        }

        // 3. Ensure primary internal storage is always checked.
        addRoot("/storage/emulated/0", "Internal Storage", false)

        return discovered.values.toList()
    }

    private fun queryMediaStoreVideos(): List<Map<String, Any>> {
        val results = LinkedHashMap<String, Map<String, Any>>()
        val uris = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                MediaStore.getExternalVolumeNames(this)
                    .map { MediaStore.Video.Media.getContentUri(it) }
                    .ifEmpty { listOf(MediaStore.Video.Media.EXTERNAL_CONTENT_URI) }
            } catch (_: Throwable) {
                listOf(MediaStore.Video.Media.EXTERNAL_CONTENT_URI)
            }
        } else {
            listOf(MediaStore.Video.Media.EXTERNAL_CONTENT_URI)
        }

        val projection = arrayOf(
            MediaStore.Video.Media.DATA,
            MediaStore.Video.Media.SIZE,
            MediaStore.Video.Media.DATE_MODIFIED,
            MediaStore.Video.Media.DURATION,
        )
        val selection = when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.R ->
                "${MediaStore.MediaColumns.IS_PENDING}=0 AND ${MediaStore.MediaColumns.IS_TRASHED}=0"
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q ->
                "${MediaStore.MediaColumns.IS_PENDING}=0"
            else -> null
        }

        for (uri in uris) {
            try {
                contentResolver.query(uri, projection, selection, null, null)?.use { cursor ->
                    val dataIdx = cursor.getColumnIndex(MediaStore.Video.Media.DATA)
                    val sizeIdx = cursor.getColumnIndex(MediaStore.Video.Media.SIZE)
                    val modIdx = cursor.getColumnIndex(MediaStore.Video.Media.DATE_MODIFIED)
                    val durIdx = cursor.getColumnIndex(MediaStore.Video.Media.DURATION)
                    while (cursor.moveToNext()) {
                        if (dataIdx < 0) continue
                        val path = cursor.getString(dataIdx) ?: continue
                        if (path.isBlank() || results.containsKey(path)) continue
                        val size = if (sizeIdx >= 0) cursor.getLong(sizeIdx) else 0L
                        if (size <= 0L) continue
                        val modSec = if (modIdx >= 0) cursor.getLong(modIdx) else 0L
                        val durationMs = if (durIdx >= 0) cursor.getLong(durIdx) else 0L
                        results[path] = mapOf(
                            "path" to path,
                            "size" to size,
                            "modifiedMillis" to modSec * 1000L,
                            "durationMs" to durationMs,
                        )
                    }
                }
            } catch (_: Throwable) {
                continue
            }
        }

        return results.values.toList()
    }

    private fun extractVideoDetails(path: String): Map<String, Any?> {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(path)
            val width = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)?.toIntOrNull()
            val height = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)?.toIntOrNull()
            val durationMs = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull()
            val bitrate = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_BITRATE)?.toLongOrNull()
            val mimeType = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_MIMETYPE)
            val rotation = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull()
            val hasAudio = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO) == "yes"
            val hasVideo = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO) == "yes"
            val frameRate = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_CAPTURE_FRAMERATE)?.toDoubleOrNull()
            } else {
                null
            }
            val computedFps = if (frameRate == null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && durationMs != null && durationMs > 0) {
                val frameCount = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_FRAME_COUNT)?.toDoubleOrNull()
                if (frameCount != null && frameCount > 0) {
                    frameCount / (durationMs / 1000.0)
                } else {
                    null
                }
            } else {
                frameRate
            }

            mapOf(
                "width" to width,
                "height" to height,
                "durationMs" to durationMs,
                "bitrate" to bitrate,
                "mimeType" to mimeType,
                "rotation" to rotation,
                "frameRate" to computedFps,
                "hasAudio" to hasAudio,
                "hasVideo" to hasVideo,
            )
        } catch (_: Throwable) {
            emptyMap()
        } finally {
            try {
                retriever.release()
            } catch (_: Throwable) {
            }
        }
    }

    private val thumbnailDir: File by lazy {
        File(cacheDir, "sv_thumbnails").apply {
            if (!exists()) {
                mkdirs()
            }
        }
    }

    private fun thumbnailCacheFile(videoPath: String, customFingerprint: String? = null): File {
        val fingerprint = if (!customFingerprint.isNullOrBlank()) {
            customFingerprint
        } else {
            val file = File(videoPath)
            try {
                if (file.exists()) {
                    "$videoPath|${file.length()}|${file.lastModified()}"
                } else {
                    videoPath
                }
            } catch (_: Throwable) {
                videoPath
            }
        }
        val hash = MessageDigest.getInstance("SHA-1")
            .digest(fingerprint.toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }
        return File(thumbnailDir, "$hash.jpg")
    }

    private val remoteThumbIndexLock = Any()

    private val remoteThumbIndexFile: File by lazy {
        File(thumbnailDir, "remote_index.tsv")
    }

    private fun isHttpUrl(value: String): Boolean =
        value.startsWith("http://", ignoreCase = true) ||
            value.startsWith("https://", ignoreCase = true)

    private fun recordRemoteThumbnail(fileName: String, url: String) {
        if (!isHttpUrl(url)) return
        synchronized(remoteThumbIndexLock) {
            try {
                val safeUrl = url.replace('\t', ' ').replace('\n', ' ').replace('\r', ' ')
                remoteThumbIndexFile.appendText("$fileName\t$safeUrl\n", Charsets.UTF_8)
            } catch (_: Throwable) {
            }
        }
    }

    private fun deleteRemoteThumbnails(prefix: String, fingerprints: List<String>) {
        // Delete explicit fingerprints (covers thumbnails cached before indexing existed).
        for (fp in fingerprints) {
            if (fp.isBlank()) continue
            try {
                thumbnailCacheFile(fp, fp).delete()
            } catch (_: Throwable) {
            }
        }
        if (prefix.isBlank()) return
        synchronized(remoteThumbIndexLock) {
            try {
                if (!remoteThumbIndexFile.exists()) return
                val kept = ArrayList<String>()
                val toDelete = HashSet<String>()
                remoteThumbIndexFile.forEachLine(Charsets.UTF_8) { line ->
                    val tab = line.indexOf('\t')
                    if (tab <= 0) return@forEachLine
                    val fileName = line.substring(0, tab)
                    val url = line.substring(tab + 1)
                    if (url.startsWith(prefix)) {
                        toDelete.add(fileName)
                    } else {
                        kept.add(line)
                    }
                }
                for (fileName in toDelete) {
                    try {
                        File(thumbnailDir, fileName).delete()
                    } catch (_: Throwable) {
                    }
                }
                if (kept.isEmpty()) {
                    remoteThumbIndexFile.delete()
                } else {
                    writeBytesAtomically(
                        remoteThumbIndexFile,
                        (kept.joinToString("\n") + "\n").toByteArray(Charsets.UTF_8),
                    )
                }
            } catch (_: Throwable) {
            }
        }
    }

    private fun writeBytesAtomically(target: File, bytes: ByteArray) {
        val tmp = File(target.parentFile, "${target.name}.${Thread.currentThread().id}.tmp")
        try {
            tmp.writeBytes(bytes)
            if (!tmp.renameTo(target)) {
                target.writeBytes(bytes)
                tmp.delete()
            }
        } catch (_: Throwable) {
            try {
                tmp.delete()
            } catch (_: Throwable) {
            }
        }
    }

    private fun loadOrExtractThumbnail(
        path: String,
        maxWidth: Int,
        quality: Int,
        fingerprint: String? = null,
        headers: Map<String, String>? = null,
        cacheOnly: Boolean = false,
        isRemote: Boolean = false,
    ): ByteArray? {
        val cacheFile = thumbnailCacheFile(path, fingerprint)
        try {
            if (cacheFile.exists() && cacheFile.length() > 0) {
                return cacheFile.readBytes()
            }
        } catch (_: Throwable) {
        }
        if (cacheOnly) {
            return null
        }
        val extracted = extractThumbnail(path, maxWidth, quality, headers, isRemote)
        if (extracted != null && extracted.isNotEmpty()) {
            writeBytesAtomically(cacheFile, extracted)
            if (isRemote || isHttpUrl(path)) {
                recordRemoteThumbnail(cacheFile.name, path)
            }
        }
        return extracted
    }

    private fun saveThumbnailToCache(
        path: String,
        rawBytes: ByteArray,
        maxWidth: Int,
        quality: Int,
        fingerprint: String? = null,
    ): ByteArray? {
        var bitmap: Bitmap? = null
        var scaled: Bitmap? = null
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, bounds)
            var sampleSize = 1
            if (bounds.outWidth > maxWidth && maxWidth > 0) {
                while (bounds.outWidth / (sampleSize * 2) >= maxWidth) {
                    sampleSize *= 2
                }
            }
            val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
            bitmap = BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size, decodeOpts)
            val targetBytes = if (bitmap != null && bitmap.width > maxWidth && bitmap.width > 0) {
                val targetHeight = (bitmap.height.toFloat() * maxWidth / bitmap.width).toInt().coerceAtLeast(1)
                scaled = Bitmap.createScaledBitmap(bitmap, maxWidth, targetHeight, true)
                val out = ByteArrayOutputStream()
                scaled.compress(Bitmap.CompressFormat.JPEG, quality.coerceIn(10, 95), out)
                out.toByteArray()
            } else if (bitmap != null && bounds.outMimeType != "image/jpeg") {
                val out = ByteArrayOutputStream()
                bitmap.compress(Bitmap.CompressFormat.JPEG, quality.coerceIn(10, 95), out)
                out.toByteArray()
            } else if (bitmap != null) {
                rawBytes
            } else {
                return null
            }
            val targetFile = thumbnailCacheFile(path, fingerprint)
            writeBytesAtomically(targetFile, targetBytes)
            if (isHttpUrl(path)) {
                recordRemoteThumbnail(targetFile.name, path)
            }
            targetBytes
        } catch (_: Throwable) {
            null
        } finally {
            if (scaled != null && scaled !== bitmap) {
                scaled?.recycle()
            }
            bitmap?.recycle()
        }
    }

    private fun extractThumbnail(
        path: String,
        maxWidth: Int,
        quality: Int,
        headers: Map<String, String>? = null,
        isRemote: Boolean = false,
    ): ByteArray? {
        val retriever = MediaMetadataRetriever()
        var bitmap: Bitmap? = null
        var scaled: Bitmap? = null
        return try {
            if (isRemote) {
                retriever.setDataSource(path, headers ?: emptyMap())
            } else {
                retriever.setDataSource(path)
            }
            bitmap = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
                retriever.getScaledFrameAtTime(
                    1_000_000L,
                    MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
                    maxWidth,
                    maxWidth,
                ) ?: retriever.getFrameAtTime(0L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
            } else {
                retriever.getFrameAtTime(1_000_000L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
                    ?: retriever.getFrameAtTime(0L, MediaMetadataRetriever.OPTION_CLOSEST_SYNC)
            }

            if (bitmap == null) {
                return null
            }

            val targetBitmap = if (bitmap.width > maxWidth && bitmap.width > 0) {
                val targetHeight = (bitmap.height.toFloat() * maxWidth / bitmap.width).toInt().coerceAtLeast(1)
                scaled = Bitmap.createScaledBitmap(bitmap, maxWidth, targetHeight, true)
                scaled
            } else {
                bitmap
            }

            val out = ByteArrayOutputStream()
            targetBitmap.compress(Bitmap.CompressFormat.JPEG, quality.coerceIn(10, 95), out)
            out.toByteArray()
        } catch (_: Throwable) {
            null
        } finally {
            try {
                retriever.release()
            } catch (_: Throwable) {
            }
            if (scaled != null && scaled !== bitmap) {
                scaled?.recycle()
            }
            bitmap?.recycle()
        }
    }

    override fun onDestroy() {
        pendingPickResult?.error("CANCELLED", "Activity destroyed", null)
        pendingPickResult = null
        pendingExportResult?.error("CANCELLED", "Activity destroyed", null)
        pendingExportResult = null
        pendingExportContent = null
        mediaExecutor.shutdown()
        networkExecutor.shutdown()
        super.onDestroy()
    }
}
