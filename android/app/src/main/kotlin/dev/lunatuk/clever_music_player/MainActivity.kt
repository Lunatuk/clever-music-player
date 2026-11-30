package dev.lunatuk.clever_music_player

import android.media.AudioManager
import android.os.Bundle
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine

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
