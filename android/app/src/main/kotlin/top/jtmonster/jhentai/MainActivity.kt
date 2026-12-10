package top.jtmonster.jhentai

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.view.KeyEvent
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant
import java.io.File
import java.util.concurrent.Executors

class MainActivity : FlutterFragmentActivity() {
    private var interceptVolumeEvent = false
    private lateinit var volumeMethodChannel: MethodChannel
    private var externalArchiveChannel: MethodChannel? = null
    private var pendingExternalArchive: Map<String, String>? = null
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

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

        // Intercept archive ACTION_VIEW before super.onCreate so third-party
        // ReceiveSharingIntentPlugin does not duplicate-copy the file on the UI thread.
        val archiveIntent = extractArchiveIntent(intent)
        if (archiveIntent != null) {
            setIntent(Intent(Intent.ACTION_MAIN))
        }

        super.onCreate(savedInstanceState)
        ioExecutor.execute { cleanupStaleExternalArchiveCache() }
        if (archiveIntent != null) {
            dispatchArchiveIntentAsync(archiveIntent)
        }
    }

    override fun onNewIntent(intent: Intent) {
        val archiveIntent = extractArchiveIntent(intent)
        if (archiveIntent != null) {
            super.onNewIntent(Intent(Intent.ACTION_MAIN))
            dispatchArchiveIntentAsync(archiveIntent)
            return
        }
        super.onNewIntent(intent)
        setIntent(intent)
    }

    private fun extractArchiveIntent(intent: Intent?): Intent? {
        if (intent == null || intent.action != Intent.ACTION_VIEW) {
            return null
        }
        val uri: Uri = intent.data ?: return null
        if (uri.scheme != "content" && uri.scheme != "file") {
            return null
        }
        return Intent(intent)
    }

    private fun dispatchArchiveIntentAsync(archiveIntent: Intent) {
        val uri = archiveIntent.data ?: return
        val mimeType = archiveIntent.type
        ioExecutor.execute {
            val payload = resolveExternalArchive(uri, mimeType) ?: return@execute
            mainHandler.post {
                val channel = externalArchiveChannel
                if (channel == null) {
                    pendingExternalArchive = payload
                } else {
                    channel.invokeMethod("openArchive", payload)
                }
            }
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

        // content:// URI: stream to temporary cache dir off the UI thread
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

    private fun cleanupStaleExternalArchiveCache() {
        try {
            val dir = File(cacheDir, "external_archives")
            if (!dir.exists()) return
            val cutoff = System.currentTimeMillis() - 24L * 60 * 60 * 1000
            dir.listFiles()?.forEach { file ->
                if (file.lastModified() < cutoff) {
                    file.delete()
                }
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
        ioExecutor.shutdown()
        super.onDestroy()
    }
}
