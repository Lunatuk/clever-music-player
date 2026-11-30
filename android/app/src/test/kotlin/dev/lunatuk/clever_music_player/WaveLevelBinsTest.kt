package dev.lunatuk.clever_music_player

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertNull
import org.junit.Test

class WaveLevelBinsTest {
    @Test
    fun measuresSilenceAndRmsAtPlaybackTimestamps() {
        val start = 6_000_000L
        val bins = WaveLevelBins(start)
        bins.add(start - 1, Short.MIN_VALUE.toInt())
        bins.add(start + WAVE_BIN_US * WAVE_BIN_COUNT, Short.MIN_VALUE.toInt())
        assertNull(bins.result())

        bins.add(start, 0)
        bins.add(start + WAVE_BIN_US, 8192)
        bins.add(start + WAVE_BIN_US + 200, -8192)
        bins.add(start + 3 * WAVE_BIN_US, Short.MIN_VALUE.toInt())
        assertArrayEquals(byteArrayOf(0, 63, 0, -1), bins.result())
    }
}
