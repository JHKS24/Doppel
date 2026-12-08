package local.androidrelay.companion.relay

import java.nio.ByteBuffer

internal object InputCoordinateTrace {
    const val CAPABILITY = "inputCoordinateTraceV1"
    const val TYPE = 126
    data class Tagged(val id: Long, val touch: ByteArray) {
        fun wrap(mapped: ByteArray): ByteArray = ByteBuffer.allocate(41).put(TYPE.toByte()).putLong(id).put(mapped).array()
    }
    fun unwrap(bytes: ByteArray): Tagged? {
        if (bytes.firstOrNull()?.toInt() != TYPE) return null
        require(bytes.size == 41 && bytes[9].toInt() == 2 && bytes[10].toInt() == 0) { "invalid" }
        val id = ByteBuffer.wrap(bytes).getLong(1)
        require(id > 0) { "invalid" }
        return Tagged(id, bytes.copyOfRange(9, 41))
    }
    private var bundledSupport: Boolean? = null
    @Synchronized fun supported(context: android.content.Context): Boolean {
        bundledSupport?.let { return it }
        return runCatching { context.assets.open("screen-engine/scrcpy-server").use(::serverSupportsTrace) }
            .getOrDefault(false).also { bundledSupport = it }
    }
    fun serverSupportsTrace(input: java.io.InputStream): Boolean = java.util.zip.ZipInputStream(input).use { zip ->
        var entry = zip.nextEntry
        while (entry != null) {
            if (entry.name == "classes.dex") {
                val out = java.io.ByteArrayOutputStream(); val chunk = ByteArray(8192)
                while (true) {
                    val count = zip.read(chunk); if (count < 0) break
                    if (out.size() + count > 2 * 1024 * 1024) return false
                    out.write(chunk, 0, count)
                }
                val symbols = out.toString("ISO-8859-1")
                return symbols.contains("getInputTraceId") && symbols.contains("Invalid pointer diagnostic")
            }
            entry = zip.nextEntry
        }
        false
    }
    fun enabled(context: android.content.Context): Boolean = local.androidrelay.companion.BuildConfig.DEBUG ||
        local.androidrelay.companion.product.ProductDeveloperMode.enabled(context)
    fun log(id: Long, route: Int, fields: String) {
        android.util.Log.i("DoppelInput", "DOPPEL_INPUT id=$id stage=2 route=$route $fields")
    }
    fun geometry(bytes: ByteArray): String {
        val b = ByteBuffer.wrap(bytes)
        return "x=${b.getInt(10)} y=${b.getInt(14)} fw=${b.getShort(18).toInt() and 65535} fh=${b.getShort(20).toInt() and 65535}"
    }
}
