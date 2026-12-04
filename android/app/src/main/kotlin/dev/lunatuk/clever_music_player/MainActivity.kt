package dev.lunatuk.clever_music_player

import android.app.ActivityManager
import android.media.AudioManager
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/** UI and background media service attach to the same Flutter engine. */
class MainActivity : AudioServiceActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        volumeControlStream = AudioManager.STREAM_MUSIC
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        registerLibraryPlugins(flutterEngine)
        if (!flutterEngine.plugins.has(WaveLevelsPlugin::class.java)) {
            flutterEngine.plugins.add(WaveLevelsPlugin())
        }
        if (!flutterEngine.plugins.has(YandexSchedulePlugin::class.java)) {
            flutterEngine.plugins.add(YandexSchedulePlugin())
        }
        val context = applicationContext
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,
            "dev.lunatuk.clever_music_player/performance").setMethodCallHandler { call, result ->
            if (call.method != "state") {
                result.notImplemented()
            } else {
                val memory = ActivityManager.MemoryInfo()
                context.getSystemService(ActivityManager::class.java).getMemoryInfo(memory)
                val power = context.getSystemService(PowerManager::class.java)
                result.success(mapOf(
                    "availableMiB" to memory.availMem / (1024 * 1024),
                    "lowMemory" to memory.lowMemory,
                    "thermal" to if (Build.VERSION.SDK_INT >= 29) power.currentThermalStatus else null,
                    "powerSave" to power.isPowerSaveMode,
                ))
            }
        }
    }
}

internal fun registerLibraryPlugins(flutterEngine: FlutterEngine) {
    if (!flutterEngine.plugins.has(AudioDocumentsPlugin::class.java)) {
        flutterEngine.plugins.add(AudioDocumentsPlugin())
    }
    if (!flutterEngine.plugins.has(AudioFingerprintPlugin::class.java)) {
        flutterEngine.plugins.add(AudioFingerprintPlugin())
    }
    if (!flutterEngine.plugins.has(DownloadPublicationPlugin::class.java)) {
        flutterEngine.plugins.add(DownloadPublicationPlugin())
    }
    if (!flutterEngine.plugins.has(PublishedAudioVerifierPlugin::class.java)) {
        flutterEngine.plugins.add(PublishedAudioVerifierPlugin())
    }
    if (!flutterEngine.plugins.has(AudioPublicationPlugin::class.java)) {
        flutterEngine.plugins.add(AudioPublicationPlugin())
    }
    if (!flutterEngine.plugins.has(AndroidMediaPlugin::class.java)) {
        flutterEngine.plugins.add(AndroidMediaPlugin())
    }
}
