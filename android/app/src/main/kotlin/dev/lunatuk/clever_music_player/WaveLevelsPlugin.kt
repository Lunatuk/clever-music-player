package dev.lunatuk.clever_music_player

import android.content.Context
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.nio.ByteOrder
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.sqrt

/** A small RMS envelope of the local file around the current playback position. */
internal class WaveLevelsPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private class Read(val id: Int) { val cancelled = AtomicBoolean(false) }

    private val worker = Executors.newSingleThreadExecutor { task ->
        Thread({
            Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
            task.run()
        }, "wave-levels")
    }
    private val main = Handler(Looper.getMainLooper())
    private val active = AtomicReference<Read?>()
    private lateinit var context: Context
    private lateinit var channel: MethodChannel

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "dev.lunatuk.clever_music_player/wave_levels")
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<Int>("id")
        if (id == null || id <= 0) {
            result.success(null)
            return
        }
        when (call.method) {
            "cancel" -> {
                active.get()?.takeIf { it.id == id }?.cancelled?.set(true)
                result.success(null)
            }
            "read" -> {
                val uri = call.argument<String>("source")?.let(Uri::parse)
                val start = call.argument<Number>("startMs")?.toLong()
                if (uri?.scheme != "content" || start == null ||
                    start !in 0..86_400_000 || start % WAVE_WINDOW_MS != 0L
                ) {
                    result.success(null)
                    return
                }
                val read = Read(id)
                if (!active.compareAndSet(null, read)) {
                    result.success(null)
                    return
                }
                worker.execute {
                    val levels = try { decode(read, uri, start) } catch (_: Exception) { null }
                    active.compareAndSet(read, null)
                    main.post { result.success(if (read.cancelled.get()) null else levels) }
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun decode(read: Read, uri: Uri, startMs: Long): ByteArray? {
        if (read.cancelled.get()) return null
        val end = SystemClock.elapsedRealtime() + 2000
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(context, uri, emptyMap())
            var track = 0
            while (track < extractor.trackCount &&
                extractor.getTrackFormat(track).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") != true
            ) track++
            if (track == extractor.trackCount || read.cancelled.get()) return null
            val format = extractor.getTrackFormat(track)
            val type = format.getString(MediaFormat.KEY_MIME) ?: return null
            extractor.selectTrack(track)
            val startUs = startMs * 1000
            val stopUs = startUs + WAVE_BIN_US * WAVE_BIN_COUNT
            if (startUs > 0) extractor.seekTo(startUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            val codec = MediaCodec.createDecoderByType(type)
            try {
                format.setInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
                codec.configure(format, null, null, 0)
                codec.start()
                var rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                var inputDone = false
                val info = MediaCodec.BufferInfo()
                val bins = WaveLevelBins(startUs)
                while (!read.cancelled.get() && SystemClock.elapsedRealtime() < end) {
                    if (!inputDone) {
                        val index = codec.dequeueInputBuffer(0)
                        if (index >= 0) {
                            val input = codec.getInputBuffer(index) ?: return null
                            val time = extractor.sampleTime
                            val length = if (time < 0 || time >= stopUs) -1
                                else extractor.readSampleData(input, 0)
                            if (length > input.capacity()) return null
                            if (length < 0) {
                                codec.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                inputDone = true
                            } else {
                                codec.queueInputBuffer(index, 0, length, time, 0)
                                extractor.advance()
                            }
                        }
                    }
                    val index = codec.dequeueOutputBuffer(info, 5000)
                    if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                        val output = codec.outputFormat
                        if (output.containsKey(MediaFormat.KEY_PCM_ENCODING) &&
                            output.getInteger(MediaFormat.KEY_PCM_ENCODING) != AudioFormat.ENCODING_PCM_16BIT
                        ) return null
                        rate = output.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        channels = output.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    }
                    if (index < 0) continue
                    try {
                        if (rate <= 0 || channels !in 1..16) return null
                        val pcm = codec.getOutputBuffer(index)?.order(ByteOrder.nativeOrder())
                        val frameSize = channels * 2
                        val frames = info.size / frameSize
                        if (pcm != null && info.size > 0 &&
                            info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0
                        ) {
                            for (frame in 0 until frames step 4) {
                                val time = info.presentationTimeUs + frame * 1_000_000L / rate
                                for (channelIndex in 0 until channels) {
                                    val offset = info.offset + frame * frameSize + channelIndex * 2
                                    bins.add(time, pcm.getShort(offset).toInt())
                                }
                            }
                        }
                    } finally {
                        codec.releaseOutputBuffer(index, false)
                    }
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
                }
                return if (read.cancelled.get()) null else bins.result()
            } finally {
                codec.release()
            }
        } finally {
            extractor.release()
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        active.get()?.cancelled?.set(true)
        worker.shutdown()
    }
}

internal const val WAVE_WINDOW_MS = 6000L
internal const val WAVE_BIN_US = 50_000L
internal const val WAVE_BIN_COUNT = 128

internal class WaveLevelBins(private val startUs: Long) {
    private val sum = LongArray(WAVE_BIN_COUNT)
    private val count = IntArray(WAVE_BIN_COUNT)

    fun add(timeUs: Long, value: Int) {
        val relative = timeUs - startUs
        if (relative < 0 || relative >= WAVE_BIN_US * WAVE_BIN_COUNT) return
        val index = (relative / WAVE_BIN_US).toInt()
        sum[index] += value.toLong() * value
        count[index]++
    }

    fun result(): ByteArray? {
        val length = count.indexOfLast { it > 0 } + 1
        if (length == 0) return null
        return ByteArray(length) { i ->
            if (count[i] == 0) 0
            else (sqrt(sum[i].toDouble() / count[i]) * (255.0 / 32768)).toInt().coerceIn(0, 255).toByte()
        }
    }
}
