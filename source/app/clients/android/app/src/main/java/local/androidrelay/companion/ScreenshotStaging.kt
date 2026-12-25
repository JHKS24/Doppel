package local.androidrelay.companion

internal object ScreenshotStaging {
    enum class Clipboard { NOT_REQUESTED, OFFERED, FAILED }
    fun commit(stage: () -> Unit, clipboardEnabled: () -> Boolean, clipboard: () -> Unit): Clipboard {
        stage()
        return try {
            if (!clipboardEnabled()) Clipboard.NOT_REQUESTED
            else { clipboard(); Clipboard.OFFERED }
        } catch (_: Exception) { Clipboard.FAILED }
    }
}
