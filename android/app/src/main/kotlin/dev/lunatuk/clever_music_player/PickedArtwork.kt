package dev.lunatuk.clever_music_player

import java.io.ByteArrayOutputStream
import java.io.InputStream

internal object PickedArtwork {
    const val MAX_BYTES = 12 * 1024 * 1024

    fun read(input: InputStream, limit: Int = MAX_BYTES): ByteArray {
        val output = ByteArrayOutputStream()
        val buffer = ByteArray(8192)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            require(count > 0 && count <= limit - output.size())
            output.write(buffer, 0, count)
        }
        require(output.size() > 0)
        return output.toByteArray()
    }
}
