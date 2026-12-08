package local.androidrelay.companion.bridge

import java.security.MessageDigest

internal object ClipboardOriginFingerprint {
    data class Attempt(val digest: String, val previousTimestamp: Long, val createdAt: Long, val sensitive: Boolean = false) {
        fun canMatch(timestamp: Long, now: Long): Boolean =
            !local.androidrelay.companion.clipboard.ClipboardPendingLifetime.expired(createdAt, now) &&
                (timestamp <= 0 || timestamp > previousTimestamp && timestamp <= createdAt)
        fun matches(text: String, timestamp: Long, now: Long): Boolean =
                canMatch(timestamp, now) &&
                text.isNotEmpty() && ClipboardOriginFingerprint.digest(text) == digest
    }

    fun matchesCurrent(savedTimestamp: Long, currentTimestamp: Long, pending: Attempt?, now: Long,
        readFallback: () -> Boolean): Boolean {
        if (currentTimestamp > 0) {
            if (currentTimestamp == savedTimestamp) return true
            if (pending?.canMatch(currentTimestamp, now) != true) return false
        }
        return readFallback()
    }

    fun digest(text: String): String = MessageDigest.getInstance("SHA-256")
        .digest(text.toByteArray(Charsets.UTF_8))
        .joinToString("") { byte -> "%02x".format(byte.toInt() and 0xff) }

    fun matches(
        savedTimestamp: Long,
        currentTimestamp: Long,
        savedDigest: String,
        currentText: String,
    ): Boolean {
        if (savedTimestamp > 0 && currentTimestamp > 0) return savedTimestamp == currentTimestamp
        return savedDigest.length == 64 && currentText.isNotEmpty() && digest(currentText) == savedDigest
    }
}
