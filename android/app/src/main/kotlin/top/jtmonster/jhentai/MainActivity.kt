package top.jtmonster.jhentai

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import android.view.KeyEvent
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant
import java.io.File

class MainActivity : FlutterFragmentActivity() {
    private var interceptVolumeEvent = false
    private lateinit var volumeMethodChannel: MethodChannel
    private var externalArchiveChannel: MethodChannel? = null
    private var pendingExternalArchive: Map<String, String>? = null

    private val supportedArchiveExtensions = setOf(
        ".zip", ".cbz", ".rar", ".cbr", ".7z", ".cb7", ".tar", ".cbt"
    )

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        GeneratedPluginRegistrant.registerWith(flutterEngine)

        volumeMethodChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "top.jtmonster.jhentai.volume.event.intercept"
        )

        volumeMethodChannel.setMethodCallHandler { call, result ->
            if (call.method == "set") {
                val value = call.arguments<Boolean>()
                if (value != null) {
                    interceptVolumeEvent = value
                }
                result.success(null)
            } else {
                result.notImplemented()
            }
        }

        externalArchiveChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "top.jtmonster.jhentai.external.archive"
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "getInitialArchive") {
                    val payload = pendingExternalArchive
                    pendingExternalArchive = null
                    result.success(payload)
                } else {
                    result.notImplemented()
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        WindowCompat.setDecorFitsSystemWindows(getWindow(), false)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            // Disable the Android splash screen fade out animation to avoid
            // a flicker before the similar frame is drawn in Flutter.
            splashScreen.setOnExitAnimationListener { splashScreenView -> splashScreenView.remove() }
        }

        super.onCreate(savedInstanceState)
        cleanupOldExternalArchiveCache()
        handleArchiveIntent(intent, isColdStart = true)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleArchiveIntent(intent, isColdStart = false)
    }

    private fun handleArchiveIntent(intent: Intent?, isColdStart: Boolean) {
        if (intent == null || intent.action != Intent.ACTION_VIEW) {
            return
        }
        val uri: Uri = intent.data ?: return
        if (uri.scheme != "content" && uri.scheme != "file") {
            return
        }

        val payload = resolveExternalArchive(uri, intent.type) ?: return
        if (isColdStart || externalArchiveChannel == null) {
            pendingExternalArchive = payload
        } else {
            externalArchiveChannel?.invokeMethod("openArchive", payload)
        }
    }

    private fun resolveExternalArchive(uri: Uri, mimeType: String?): Map<String, String>? {
        if (uri.scheme == "file") {
            val filePath = uri.path ?: return null
            val lower = filePath.lowercase()
            if (supportedArchiveExtensions.none { lower.endsWith(it) }) {
                return null
            }
            val name = File(filePath).nameWithoutExtension
            return mapOf(
                "path" to filePath,
                "title" to name,
                "sourceKey" to filePath
            )
        }

        // content:// URI: stream to temporary cache dir without copying to download dir
        val displayName = queryDisplayName(uri) ?: inferFallbackFileName(mimeType) ?: return null
        val lower = displayName.lowercase()
        val finalName = if (supportedArchiveExtensions.any { lower.endsWith(it) }) {
            displayName
        } else {
            val ext = extensionFromMime(mimeType) ?: return null
            "$displayName$ext"
        }

        val safeName = finalName.replace(Regex("[/\\\\:*?\"<>|]"), "_")
        val cacheDir = File(cacheDir, "external_archives").apply { mkdirs() }
        val outFile = File(cacheDir, "${System.currentTimeMillis()}_$safeName")

        return try {
            contentResolver.openInputStream(uri)?.use { input ->
                outFile.outputStream().use { output ->
                    input.copyTo(output, bufferSize = 65536)
                }
            } ?: return null

            val title = File(safeName).nameWithoutExtension
            mapOf(
                "path" to outFile.absolutePath,
                "title" to title,
                "sourceKey" to uri.toString()
            )
        } catch (_: Exception) {
            outFile.delete()
            null
        }
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) cursor.getString(0) else null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun inferFallbackFileName(mimeType: String?): String? {
        val ext = extensionFromMime(mimeType) ?: return null
        return "comic$ext"
    }

    private fun extensionFromMime(mimeType: String?): String? {
        return when (mimeType?.lowercase()) {
            "application/zip", "application/x-cbz", "application/vnd.comicbook+zip" -> ".cbz"
            "application/x-rar-compressed", "application/vnd.rar", "application/x-cbr", "application/vnd.comicbook-rar" -> ".cbr"
            "application/x-7z-compressed", "application/x-cb7" -> ".cb7"
            "application/x-tar", "application/x-cbt" -> ".cbt"
            else -> null
        }
    }

    private fun cleanupOldExternalArchiveCache() {
        try {
            val dir = File(cacheDir, "external_archives")
            if (dir.exists()) {
                dir.listFiles()?.forEach { it.delete() }
            }
        } catch (_: Exception) {
        }
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (interceptVolumeEvent && (keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN)) {
            volumeMethodChannel.invokeMethod(
                "event",
                if (keyCode == KeyEvent.KEYCODE_VOLUME_UP) 1 else -1
            )
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent?): Boolean {
        if (interceptVolumeEvent && (keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN)) {
            return true
        }
        return super.onKeyUp(keyCode, event)
    }

    override fun onDestroy() {
        volumeMethodChannel.setMethodCallHandler(null)
        externalArchiveChannel?.setMethodCallHandler(null)
        super.onDestroy()
    }
}
