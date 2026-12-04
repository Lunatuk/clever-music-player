package dev.lunatuk.clever_music_player

import android.Manifest
import android.app.Activity
import android.app.job.JobInfo
import android.app.job.JobScheduler
import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.PersistableBundle
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.TimeUnit

internal const val YANDEX_JOB_CHANNEL = "dev.lunatuk.clever_music_player/yandex_schedule"
private const val JOB_ID = 0x434d50
internal const val MANUAL_JOB_ID = 0x434d52

class YandexSchedulePlugin : FlutterPlugin, ActivityAware {
    private lateinit var context: Context
    private lateinit var channel: MethodChannel
    private var activity: Activity? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, YANDEX_JOB_CHANNEL)
        YandexJobRuntime.registerApp(channel)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "attachApp" -> YandexJobRuntime.attachApp(channel, result)
                "ready" -> {
                    replaceLegacyManualJob(context)
                    YandexJobRuntime.setAppReady(channel)
                    result.success(manualPending(context))
                }
                "startManual" -> try {
                    val request = requireNotNull(call.argument<Number>("request")).toLong()
                    result.success(startManual(request))
                } catch (_: Exception) {
                    result.error("manualSchedule", null, null)
                }
                "stopManual" -> {
                    YandexJobRuntime.stopManual(context)
                    result.success(null)
                }
                "manualProgress" -> {
                    YandexJobRuntime.progress(channel, call.argument<Int>("completed") ?: 0)
                    result.success(null)
                }
                "configure" -> {
                    try {
                        configure(
                            call.argument<Boolean>("enabled") == true,
                            call.argument<Int>("hours") ?: 24,
                            call.argument<Boolean>("unmetered") != false,
                            call.argument<Boolean>("charging") == true,
                        )
                        result.success(null)
                    } catch (_: Exception) {
                        result.error("schedule", null, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun startManual(request: Long): Boolean {
        if (request <= 0L || manualPending(context)) return false
        val scheduled = scheduleManualJob(context, request, allowExpedited = true)
        if (scheduled) {
            YandexJobRuntime.cancelAuto()
            channel.invokeMethod("manualPending", true)
            requestNotifications()
        }
        return scheduled
    }

    private fun requestNotifications() {
        if (Build.VERSION.SDK_INT < 33 ||
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        ) return
        activity?.let { host ->
            val prefs = context.getSharedPreferences("yandex_schedule", Context.MODE_PRIVATE)
            if (!prefs.getBoolean("notification_prompted", false)) {
                prefs.edit().putBoolean("notification_prompted", true).apply()
                host.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), JOB_ID and 0xffff)
            }
        }
    }

    private fun configure(enabled: Boolean, hours: Int, unmetered: Boolean, charging: Boolean) {
        val scheduler = context.getSystemService(JobScheduler::class.java)
        val pending = scheduler.getPendingJob(JOB_ID)
        if (!enabled) {
            if (pending != null) scheduler.cancel(JOB_ID)
            return
        }
        require(hours in listOf(6, 12, 24, 48))
        val extras = PersistableBundle().apply {
            putInt("hours", hours)
            putBoolean("unmetered", unmetered)
            putBoolean("charging", charging)
        }
        if (pending?.extras?.let {
                it.getInt("hours") == hours &&
                    it.getBoolean("unmetered") == unmetered &&
                    it.getBoolean("charging") == charging
            } == true) return

        val builder = JobInfo.Builder(JOB_ID, ComponentName(context, YandexUpdateJobService::class.java))
            .setExtras(extras)
            .setPersisted(true)
            .setPeriodic(TimeUnit.HOURS.toMillis(hours.toLong()))
            .setRequiresCharging(charging)
            .setRequiredNetworkType(
                if (unmetered) JobInfo.NETWORK_TYPE_UNMETERED else JobInfo.NETWORK_TYPE_ANY
            )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) builder.setRequiresBatteryNotLow(true)
        check(scheduler.schedule(builder.build()) == JobScheduler.RESULT_SUCCESS)
        if (pending == null) requestNotifications()
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        YandexJobRuntime.detachApp(channel)
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        channel.invokeMethod("probe", null, object : MethodChannel.Result {
            override fun success(result: Any?) {
                if (result == true) {
                    replaceLegacyManualJob(context)
                    YandexJobRuntime.setAppReady(channel)
                    channel.invokeMethod("manualPending", manualPending(context))
                }
            }
            override fun error(code: String, message: String?, details: Any?) = Unit
            override fun notImplemented() = Unit
        })
    }
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)
    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()
    override fun onDetachedFromActivity() { activity = null }
}

internal fun manualPending(context: Context): Boolean =
    context.getSystemService(JobScheduler::class.java).getPendingJob(MANUAL_JOB_ID) != null

/** Replace the persisted 0.31.0 job while keeping its Dart request and batch. */
internal fun replaceLegacyManualJob(context: Context) {
    if (Build.VERSION.SDK_INT < 34) return
    val old = context.getSystemService(JobScheduler::class.java).getPendingJob(MANUAL_JOB_ID)
    if (old?.isUserInitiated != true) return
    val request = old.extras.getLong("request")
    if (request > 0) scheduleManualJob(context, request, allowExpedited = false)
}

private fun scheduleManualJob(context: Context, request: Long, allowExpedited: Boolean): Boolean {
    val scheduler = context.getSystemService(JobScheduler::class.java)
    fun schedule(expedited: Boolean): Boolean {
        val job = JobInfo.Builder(MANUAL_JOB_ID, ComponentName(context, YandexUpdateJobService::class.java))
            .setPersisted(true)
            .setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY)
            .setExtras(PersistableBundle().apply { putLong("request", request) })
        if (Build.VERSION.SDK_INT >= 31 && expedited) job.setExpedited(true)
        if (Build.VERSION.SDK_INT >= 33 && !expedited) job.setPriority(JobInfo.PRIORITY_HIGH)
        return try {
            scheduler.schedule(job.build()) == JobScheduler.RESULT_SUCCESS
        } catch (_: IllegalStateException) {
            false
        } catch (_: IllegalArgumentException) {
            false
        }
    }
    return allowExpedited && Build.VERSION.SDK_INT >= 31 && schedule(true) || schedule(false)
}
