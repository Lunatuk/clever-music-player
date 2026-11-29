package dev.lunatuk.clever_music_player

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobParameters
import android.app.job.JobService
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Handler
import android.os.Looper
import com.github.dart_lang.jni.JniPlugin
import com.github.dart_lang.jni_flutter.JniFlutterPlugin
import com.it_nomads.fluttersecurestorage.FlutterSecureStoragePlugin
import eu.simonbinder.sqlite3_flutter_libs.Sqlite3FlutterLibsPlugin
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterJNI
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.TimeUnit

private const val NOTIFICATION_ID = 0x434d51
private const val NOTIFICATION_CHANNEL = "yandex_auto_update"

class YandexUpdateJobService : JobService() {
    override fun onStartJob(params: JobParameters): Boolean {
        if (!hasAllowedDefaultNetwork(params)) return false
        return YandexJobRuntime.start(this, params)
    }

    internal fun hasAllowedDefaultNetwork(params: JobParameters): Boolean {
        val connectivity = getSystemService(ConnectivityManager::class.java)
        val active = connectivity.activeNetwork ?: return false
        val capabilities = connectivity.getNetworkCapabilities(active) ?: return false
        return !params.extras.getBoolean("unmetered") ||
            capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
    }

    override fun onStopJob(params: JobParameters): Boolean {
        YandexJobRuntime.stop(this, params)
        return false
    }

    internal fun showProgress() {
        val manager = getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled()) return
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(NotificationChannel(
                NOTIFICATION_CHANNEL, "Автообновление музыки", NotificationManager.IMPORTANCE_LOW
            ))
            Notification.Builder(this, NOTIFICATION_CHANNEL)
                .setTimeoutAfter(TimeUnit.MINUTES.toMillis(8))
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val stop = PendingIntent.getBroadcast(
            this, NOTIFICATION_ID, Intent(this, CancelYandexUpdateReceiver::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val open = PendingIntent.getActivity(
            this, NOTIFICATION_ID, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val notification = builder
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle("Обновление библиотеки")
            .setContentText("Проверяем выбранные коллекции Яндекс Музыки")
            .setContentIntent(open)
            .setProgress(0, 0, true)
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .addAction(Notification.Action.Builder(null, "Остановить", stop).build())
            .build()
        try {
            manager.notify(NOTIFICATION_ID, notification)
        } catch (_: SecurityException) {
            // A permission revoked during a job does not prevent downloads.
        }
    }

    internal fun hideProgress() {
        getSystemService(NotificationManager::class.java).cancel(NOTIFICATION_ID)
    }
}

class CancelYandexUpdateReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) { YandexJobRuntime.cancel() }
}

/**
 * Main-thread owner of one job. An attached application serves it on its
 * existing repositories. A cold job owns the database until its engine drains.
 */
internal object YandexJobRuntime {
    private val handler = Handler(Looper.getMainLooper())
    private var app: MethodChannel? = null
    private var appReady = false
    private var appWaiting: MethodChannel.Result? = null
    private var work: Work? = null

    private class Work(val service: YandexUpdateJobService, val params: JobParameters) {
        var engine: FlutterEngine? = null
        var channel: MethodChannel? = null
        var started = false
        var cancelled = false
        var stoppedBySystem = false
        var networkCallback: ConnectivityManager.NetworkCallback? = null
        lateinit var timeout: Runnable
    }

    fun registerApp(channel: MethodChannel) {
        app = channel
        appReady = false
    }

    fun attachApp(channel: MethodChannel, result: MethodChannel.Result) {
        if (app !== channel) registerApp(channel)
        val active = work
        if (active?.engine == null) {
            result.success(null)
        } else {
            // Finish the cold connection before the GUI opens another one.
            appWaiting = result
            cancel()
        }
    }

    fun setAppReady(channel: MethodChannel) {
        if (app === channel) appReady = true
    }

    fun detachApp(channel: MethodChannel) {
        if (app !== channel) return
        app = null
        appReady = false
        appWaiting = null
        work?.takeIf { it.engine == null }?.let { finish(it) }
    }

    fun start(service: YandexUpdateJobService, params: JobParameters): Boolean {
        if (work != null || (app != null && !appReady)) {
            handler.post { service.jobFinished(params, true) }
            return true
        }
        val active = Work(service, params)
        work = active
        // Bound work so cancellation and job completion fit the OS deadline.
        active.timeout = Runnable { if (work === active) cancel() }
        handler.postDelayed(active.timeout, TimeUnit.MINUTES.toMillis(8))
        handler.post {
            if (work !== active) return@post
            val interactive = app
            if (interactive != null && appReady) {
                run(active, interactive)
            } else if (interactive == null) {
                startCold(active)
            } else {
                finish(active, retry = true)
            }
        }
        return true
    }

    private fun startCold(active: Work) {
        try {
            val context = active.service.applicationContext
            // The generated registrant includes audio_service, which binds
            // the real media service during engine attachment.
            val engine = FlutterEngine(context, null, FlutterJNI(), null, false)
            active.engine = engine
            engine.plugins.add(FlutterSecureStoragePlugin())
            engine.plugins.add(JniPlugin())
            engine.plugins.add(JniFlutterPlugin())
            engine.plugins.add(Sqlite3FlutterLibsPlugin())
            registerLibraryPlugins(engine)
            val channel = MethodChannel(engine.dartExecutor.binaryMessenger, YANDEX_JOB_CHANNEL)
            active.channel = channel
            channel.setMethodCallHandler { call, result ->
                if (call.method == "ready" && work === active && !active.started) {
                    result.success(null)
                    run(active, channel)
                } else {
                    result.notImplemented()
                }
            }
            val bundle = FlutterInjector.instance().flutterLoader().findAppBundlePath()
            engine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint(bundle, "yandexScheduleBackground")
            )
        } catch (_: Exception) {
            finish(active)
        }
    }

    private fun run(active: Work, channel: MethodChannel) {
        if (!active.service.hasAllowedDefaultNetwork(active.params)) {
            finish(active)
            return
        }
        active.channel = channel
        active.started = true
        val connectivity = active.service.getSystemService(ConnectivityManager::class.java)
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onLost(network: Network) = checkNetwork()
            override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) = checkNetwork()
            private fun checkNetwork() {
                handler.post {
                    if (work === active && !active.service.hasAllowedDefaultNetwork(active.params)) {
                        cancel()
                    }
                }
            }
        }
        connectivity.registerDefaultNetworkCallback(callback)
        active.networkCallback = callback
        active.service.showProgress()
        channel.invokeMethod("run", null, object : MethodChannel.Result {
            override fun success(result: Any?) { finish(active) }
            override fun error(code: String, message: String?, details: Any?) { finish(active) }
            override fun notImplemented() { finish(active) }
        })
    }

    fun stop(service: YandexUpdateJobService, params: JobParameters) {
        val active = work ?: return
        if (active.service !== service || active.params.jobId != params.jobId) return
        active.stoppedBySystem = true
        cancel()
    }

    fun cancel() {
        val active = work ?: return
        if (active.cancelled) return
        active.cancelled = true
        if (!active.started) {
            finish(active)
        } else {
            active.channel?.invokeMethod("cancel", null)
        }
    }

    private fun finish(active: Work, retry: Boolean = false) {
        if (work !== active) return
        work = null
        handler.removeCallbacks(active.timeout)
        active.networkCallback?.let {
            active.service.getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(it)
        }
        active.service.hideProgress()
        if (!active.stoppedBySystem) active.service.jobFinished(active.params, retry)
        val engine = active.engine
        if (engine != null) {
            active.channel?.setMethodCallHandler(null)
            // Destruction must happen after the current Dart message callback.
            handler.post {
                engine.destroy()
                appWaiting?.success(null)
                appWaiting = null
            }
        }
    }
}
