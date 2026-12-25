package local.androidrelay.companion.clipboard

import android.content.ClipDescription

internal enum class ClipboardCaptureRejection { SENSITIVE }
internal class ClipboardCaptureRejected(val reason: ClipboardCaptureRejection) : IllegalStateException("sensitive_clipboard")

internal object ClipboardPrivacy {
    private val header = Regex("(?:^|\\s)(?:--header|-H)\\s+[\\\"']?(?:x-api-key|api-key|authorization)\\s*:\\s*(?:bearer\\s+)?(sk-[A-Za-z0-9_-]+)(?=[\\\"'\\s]|$)",RegexOption.IGNORE_CASE)
    private fun credential(token:String) = token.startsWith("sk-") && token.length>=35 && token.drop(3).all {
        it in 'A'..'Z' || it in 'a'..'z' || it in '0'..'9' || it=='-' || it=='_'
    }
    fun containsAutomaticSecret(text: String): Boolean = credential(text.trim()) ||
        (text.contains("--header",true) || text.contains("-h",true)) && header.findAll(text).any {credential(it.groupValues[1])}
    fun isSensitive(description: ClipDescription?): Boolean =
        description?.extras?.getBoolean(ClipDescription.EXTRA_IS_SENSITIVE, false) == true

    fun requireAutomatic(description: ClipDescription?) {
        if (isSensitive(description)) throw ClipboardCaptureRejected(ClipboardCaptureRejection.SENSITIVE)
    }
    fun requireAutomaticText(text: String,automatic:Boolean) {
        if (automatic && containsAutomaticSecret(text)) throw ClipboardCaptureRejected(ClipboardCaptureRejection.SENSITIVE)
    }
    fun markSensitive(clip: android.content.ClipData): android.content.ClipData = clip.apply {
        description.extras = android.os.PersistableBundle().apply {
            putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
        }
    }
}

internal object ClipboardPendingLifetime {
    const val MILLISECONDS = 10 * 60 * 1_000L
    fun expired(createdAt: Long, now: Long): Boolean =
        createdAt <= 0 || createdAt > now + 5_000 || now - createdAt >= MILLISECONDS
}
