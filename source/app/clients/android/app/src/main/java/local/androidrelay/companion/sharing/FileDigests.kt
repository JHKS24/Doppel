package local.androidrelay.companion.sharing

import local.androidrelay.companion.protocolv2.V2Bytes
import java.io.File
import java.security.MessageDigest

object FileDigests {
    fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().buffered().use { input ->
            val buffer = ByteArray(1024 * 1024)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                digest.update(buffer, 0, count)
            }
        }
        return V2Bytes.hex(digest.digest())
    }
}
