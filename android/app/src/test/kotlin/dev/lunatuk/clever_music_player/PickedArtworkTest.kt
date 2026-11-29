package dev.lunatuk.clever_music_player

import org.junit.Assert.assertArrayEquals
import org.junit.Test
import java.io.ByteArrayInputStream

class PickedArtworkTest {
    @Test fun readsUpToTheLimitEvenWithMultipleChunks() {
        val bytes = ByteArray(8200) { (it % 41).toByte() }
        assertArrayEquals(bytes, PickedArtwork.read(ByteArrayInputStream(bytes), bytes.size))
    }

    @Test(expected = IllegalArgumentException::class)
    fun rejectsDataPastTheLimit() {
        PickedArtwork.read(ByteArrayInputStream(ByteArray(8200)), 8199)
    }

    @Test(expected = IllegalArgumentException::class)
    fun rejectsEmptyInput() {
        PickedArtwork.read(ByteArrayInputStream(ByteArray(0)), 100)
    }
}
