package dev.lunatuk.clever_music_player

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.job.JobParameters
import android.app.job.JobService
import android.app.job.JobScheduler
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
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
private const val MANUAL_NOTIFICATION_CHANNEL = "yandex_manual_download"

private val JobParameters.manual get() = jobId == MANUAL_JOB_ID

class YandexUpdateJobService : JobService() {
    override fun onStartJob(params: JobParameters): Boolean {
        if (params.manual && Build.VERSION.SDK_INT >= 34 && params.isUserInitiatedJob) {
            replaceLegacyManualJob(this)
            return false
        }
        if (!params.manual && !hasAllowedDefaultNetwork(params)) return false
        if (params.manual) showProgress(params)
        return YandexJobRuntime.start(this, params)
    }

    internal fun hasAllowedDefaultNetwork(params: JobParameters): Boolean {
        val connectivity = getSystemService(ConnectivityManager::class.java)
        val active = connectivity.activeNetwork ?: return false
        val capabilities = connectivity.getNetworkCapabilities(active) ?: return false
        return !params.extras.getBoolean("unmetered") ||
            capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
    }

    override fun onStopJob(params: JobParameters): Boolean =
        YandexJobRuntime.stop(this, params)

    internal fun showProgress(params: JobParameters, completed: Int = 0) {
        val manager = getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled()) return
        val notificationId = if (params.manual) MANUAL_JOB_ID else NOTIFICATION_ID
        val channel = if (params.manual) MANUAL_NOTIFICATION_CHANNEL else NOTIFICATION_CHANNEL
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(NotificationChannel(
                channel, if (params.manual) "Загрузка музыки" else "Автообновление музыки",
                NotificationManager.IMPORTANCE_LOW
            ))
            Notification.Builder(this, channel).apply {
                if (!params.manual) setTimeoutAfter(TimeUnit.MINUTES.toMillis(8))
            }
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val stop = PendingIntent.getBroadcast(
            this, notificationId, Intent(this, CancelYandexUpdateReceiver::class.java)
                .putExtra("manual", params.manual),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val open = PendingIntent.getActivity(
            this, notificationId, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val notification = builder
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setContentTitle(if (params.manual) "Загрузка музыки" else "Обновление библиотеки")
            .setContentText(if (completed > 0) "Добавлено треков: $completed"
                else "Обновляем библиотеку из Яндекс Музыки")
            .setContentIntent(open)
            .setProgress(0, 0, true)
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .addAction(Notification.Action.Builder(null, "Остановить", stop).build())
            .build()
        try {
            manager.notify(notificationId, notification)
        } catch (_: SecurityException) {
            // A permission revoked during a job does not prevent downloads.
        }
    }

    internal fun hideProgress(params: JobParameters) {
        getSystemService(NotificationManager::class.java)
            .cancel(if (params.manual) MANUAL_JOB_ID else NOTIFICATION_ID)
    }
}

class CancelYandexUpdateReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.getBooleanExtra("manual", false)) YandexJobRuntime.stopManual(context)
        else YandexJobRuntime.cancelAuto()
    }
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
        var userStopped = false
        var retry = false
        var completed = 0
        var startedAt = 0L
        var lastProgress = 0L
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
            cancel(active, retry = active.params.manual, cause = CancelCause.APP_HANDOFF)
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
        work?.takeIf { it.engine == null }?.let { finish(it, retry = it.params.manual) }
    }

    fun start(service: YandexUpdateJobService, params: JobParameters): Boolean {
        if (work != null || (app != null && !appReady) ||
            (!params.manual && manualPending(service))) {
            handler.post { service.jobFinished(params, true) }
            return true
        }
        val active = Work(service, params)
        work = active
        // A cold engine that never calls ready must release the system slot.
        active.timeout = Runnable {
            if (work === active) cancel(active, retry = params.manual && !active.started)
        }
        handler.postDelayed(active.timeout, TimeUnit.SECONDS.toMillis(30))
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
                when {
                    call.method == "ready" && work === active && !active.started -> {
                        result.success(null)
                        run(active, channel)
                    }
                    call.method == "manualProgress" -> {
                        progress(channel, call.argument<Int>("completed") ?: 0)
                        result.success(null)
                    }
                    else -> result.notImplemented()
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
            finish(active, retry = active.params.manual)
            return
        }
        active.channel = channel
        active.started = true
        active.startedAt = SystemClock.elapsedRealtime()
        handler.removeCallbacks(active.timeout)
        if (!active.params.manual) handler.postDelayed(active.timeout, TimeUnit.MINUTES.toMillis(8))
        val connectivity = active.service.getSystemService(ConnectivityManager::class.java)
        // JobScheduler monitors the required network for manual transfers.
        // Keep the extra default-network check only for the schedule's Wi-Fi rule.
        if (active.params.extras.getBoolean("unmetered")) {
            val callback = object : ConnectivityManager.NetworkCallback() {
                override fun onLost(network: Network) = checkNetwork()
                override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) = checkNetwork()
                private fun checkNetwork() {
                    handler.post {
                        if (work === active && !active.service.hasAllowedDefaultNetwork(active.params)) {
                            cancel(active)
                        }
                    }
                }
            }
            connectivity.registerDefaultNetworkCallback(callback)
            active.networkCallback = callback
        }
        if (!active.params.manual) active.service.showProgress(active.params)
        val request = if (active.params.manual) active.params.extras.getLong("request") else null
        channel.invokeMethod(if (request == null) "run" else "runManual", request, object : MethodChannel.Result {
            override fun success(result: Any?) {
                finish(active, retry = active.params.manual && result == true)
            }
            override fun error(code: String, message: String?, details: Any?) { finish(active) }
            override fun notImplemented() { finish(active) }
        })
    }

    fun stop(service: YandexUpdateJobService, params: JobParameters): Boolean {
        if (params.manual && Build.VERSION.SDK_INT >= 34 && params.isUserInitiatedJob) return false
        val active = work?.takeIf { it.service === service && it.params.jobId == params.jobId }
        val stopReason = if (Build.VERSION.SDK_INT >= 31) params.stopReason else null
        val userStopped = stopReason == JobParameters.STOP_REASON_USER || active?.userStopped == true
        val retry = params.manual && !userStopped
        if (active == null) return retry
        active.stoppedBySystem = true
        cancel(active, retry, CancelCause.SYSTEM, stopReason)
        return retry
    }

    fun stopManual(context: Context) {
        work?.takeIf { it.params.manual }?.let {
            it.userStopped = true
            cancel(it, cause = CancelCause.USER)
        }
        context.getSystemService(JobScheduler::class.java).cancel(MANUAL_JOB_ID)
        app?.invokeMethod("manualPending", false)
    }

    fun cancelAuto() {
        work?.takeUnless { it.params.manual }?.let { cancel(it) }
    }

    fun progress(channel: MethodChannel, completed: Int) {
        val active = work?.takeIf { it.params.manual && it.channel === channel && !it.cancelled }
            ?: return
        val now = SystemClock.elapsedRealtime()
        if (completed <= active.completed || now - active.lastProgress < 1000) return
        active.completed = completed
        active.lastProgress = now
        active.service.showProgress(active.params, completed)
    }

    private enum class CancelCause(val code: Int) { SYSTEM(1), USER(2), APP_HANDOFF(3) }

    private fun cancel(active: Work, retry: Boolean = false,
                       cause: CancelCause? = null, stopReason: Int? = null) {
        active.retry = (active.retry || retry) && !active.userStopped
        if (active.cancelled) return
        active.cancelled = true
        if (!active.started) {
            finish(active)
        } else {
            if (active.params.manual) {
                active.channel?.invokeMethod("cancelManual", mapOf(
                    "cause" to cause?.code,
                    "reason" to stopReason,
                    "retry" to active.retry,
                    "elapsedMs" to (SystemClock.elapsedRealtime() - active.startedAt),
                ))
            } else {
                active.channel?.invokeMethod("cancel", null)
            }
        }
    }

    private fun finish(active: Work, retry: Boolean = false) {
        if (work !== active) return
        val again = (active.retry || retry) && !active.userStopped
        work = null
        handler.removeCallbacks(active.timeout)
        active.networkCallback?.let {
            active.service.getSystemService(ConnectivityManager::class.java).unregisterNetworkCallback(it)
        }
        active.service.hideProgress(active.params)
        if (!active.stoppedBySystem) active.service.jobFinished(active.params, again)
        if (active.params.manual) app?.invokeMethod("manualPending", again)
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
