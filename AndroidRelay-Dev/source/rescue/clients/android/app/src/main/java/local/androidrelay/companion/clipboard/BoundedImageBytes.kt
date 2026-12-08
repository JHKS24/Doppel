package local.androidrelay.companion.clipboard

import java.io.ByteArrayOutputStream
import java.io.InputStream

object BoundedImageBytes {
    const val MAX_BYTES = 20 * 1024 * 1024
    fun read(input: InputStream): ByteArray {
        val result = ByteArrayOutputStream()
        val buffer = ByteArray(32_768)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            if (count == 0) continue
            require(result.size() <= MAX_BYTES - count) { "image_too_large" }
            result.write(buffer, 0, count)
        }
        require(result.size() > 0) { "empty_image" }
        return result.toByteArray()
    }
}
