package local.androidrelay.companion.bridge

import local.androidrelay.companion.protocolv2.V2Bytes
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
        if (currentTimestamp > 0 && savedTimestamp != UNREAD) {
            if (currentTimestamp == savedTimestamp) return true
            if (pending?.canMatch(currentTimestamp, now) != true) return false
        }
        return readFallback()
    }

    const val UNREAD = -1L
    fun saved(timestamp: Long): Long = if (timestamp == 0L) UNREAD else timestamp

    fun digest(text: String): String = V2Bytes.hex(MessageDigest.getInstance("SHA-256")
        .digest(text.toByteArray(Charsets.UTF_8)))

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
