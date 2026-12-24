package local.androidrelay.companion.relay

import java.io.InputStream
import java.security.MessageDigest

internal class GatewayAssetDigest {
    private var cached: String? = null

    @Synchronized fun get(open: () -> InputStream): String = cached ?: open().use { input ->
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(32768)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) break
            digest.update(buffer, 0, count)
        }
        digest.digest().joinToString("") { "%02x".format(it) }
    }.also { cached = it }
}
