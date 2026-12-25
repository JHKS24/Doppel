package local.androidrelay.companion.relay

internal object ScreenVideoSuspension {
    const val CAPABILITY = "screenVideoSuspensionV1"
    const val OWNER_CAPABILITY = "screenVideoOwnerSuspensionV1"
    const val TYPE = 125
    fun isVisibility(bytes: ByteArray) = bytes.size == 2 && bytes[0].toInt() == TYPE && bytes[1].toInt() in 0..1
    private var bundledSupport: Boolean? = null

    @Synchronized fun supported(context: android.content.Context): Boolean {
        bundledSupport?.let { return it }
        return runCatching { context.assets.open("screen-engine/scrcpy-server").use(::serverSupported) }
            .getOrDefault(false).also { bundledSupport = it }
    }

    fun serverSupported(input: java.io.InputStream): Boolean = java.util.zip.ZipInputStream(input).use { zip ->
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
                return symbols.contains("setVideoPaused") && symbols.contains("awaitCapture") && symbols.contains("Invalid video suspension")
            }
            entry = zip.nextEntry
        }
        false
    }
}

internal class VideoProductionSuspension(initialPaused: Boolean = false,
    private val suspendProduction: () -> Unit, private val resumeProduction: () -> Unit) {
    @Volatile var paused = initialPaused
        private set
    fun setPaused(value: Boolean) {
        if (paused == value) return
        paused = value
        if (value) suspendProduction() else resumeProduction()
    }
    fun whenVisible(action: () -> Unit) { if (!paused) action() }
}
