package local.androidrelay.companion.bridge

import local.androidrelay.companion.UiText

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import org.json.JSONObject
import local.androidrelay.companion.clipboard.ClipboardPendingLifetime
import local.androidrelay.companion.clipboard.ClipboardPrivacy

object ClipboardBridgeStore {
    @Synchronized
    fun offerForMac(context: Context, text: String, source: String, observedAt: Long = System.currentTimeMillis()): Boolean {
        val bounded = TransferContract.boundedClipboardText(text)
        if (bounded.isEmpty()) return false
        val preferences = preferences(context)
        val nextRevision = preferences.getLong(KEY_REVISION, 0) + 1
        return preferences.edit()
            .putLong(KEY_REVISION, nextRevision)
            .putBoolean(KEY_AVAILABLE, true)
            .putString(KEY_TEXT, bounded)
            .putString(KEY_SOURCE, source)
            .putInt(KEY_CHARACTER_COUNT, bounded.length)
            .putLong(KEY_UPDATED_AT, ClipboardObservationTime.forPublication(observedAt, System.currentTimeMillis()))
            .commit()
    }

    @Synchronized
    fun setFromMac(context: Context, text: String, observedAt: Long? = null): Boolean =
        writeFromMac(context, text, observedAt) == MacWriteResult.APPLIED

    enum class MacWriteResult { APPLIED, OBSOLETE, FAILED, UNVERIFIED }
    private var pendingMacOrigin: ClipboardOriginFingerprint.Attempt? = null

    fun lastReceivedImage(context: Context, after: Long? = null) = preferences(context).getString(KEY_LAST_IMAGE, null)
        ?.takeIf { after == null || revision(context) == after + 1 }

    @Synchronized fun recordImageFromMac(context: Context, timestamp: Long, id: String): Boolean {
        pendingMacOrigin = null
        val prefs = preferences(context)
        return prefs.edit().putLong(KEY_REVISION, prefs.getLong(KEY_REVISION, 0) + 1)
            .putBoolean(KEY_AVAILABLE, false).remove(KEY_TEXT).remove(KEY_MAC_CLIP_DIGEST)
            .putString(KEY_SOURCE, SOURCE_MAC).putInt(KEY_CHARACTER_COUNT, 0).putString(KEY_LAST_IMAGE, id)
            .putLong(KEY_UPDATED_AT, System.currentTimeMillis())
            .putLong(KEY_MAC_CLIP_TIMESTAMP, ClipboardOriginFingerprint.saved(timestamp)).commit()
    }

    private fun failedReadback(context: Context, reason: local.androidrelay.companion.relay.ClipboardApplyFailure): MacWriteResult {
        val locked = runCatching { context.getSystemService(android.app.KeyguardManager::class.java)?.isDeviceLocked }.getOrNull()
        local.androidrelay.companion.relay.RelayFailureDiagnostics.clipboardReadback(reason, locked)
        return MacWriteResult.UNVERIFIED
    }

    @Synchronized
    fun writeFromMac(context: Context, text: String, observedAt: Long? = null, sensitive: Boolean = false): MacWriteResult {
        val bounded = TransferContract.boundedClipboardText(text)
        if (bounded.isEmpty()) return MacWriteResult.FAILED
        var dispatched = false
        return try {
            val clipboard = context.getSystemService(ClipboardManager::class.java)
            val prefs = preferences(context)
            expire(context)
            val pendingPhoneCopyAt = if (prefs.getBoolean(KEY_AVAILABLE, false) && prefs.getString(KEY_SOURCE, null) == SOURCE_ANDROID)
                prefs.getLong(KEY_UPDATED_AT, 0) else 0L
            val systemCopyAt = clipboard.primaryClipDescription?.timestamp ?: 0L
            val phoneCopyAt = maxOf(pendingPhoneCopyAt, systemCopyAt.takeIf { it != prefs.getLong(KEY_MAC_CLIP_TIMESTAMP, 0) } ?: 0L)
            if (!ClipboardArrivalPolicy.shouldApply(observedAt, phoneCopyAt, android.os.Build.VERSION.SDK_INT,
                    System.currentTimeMillis(), sensitive)) return MacWriteResult.OBSOLETE
            val privilegedTimestamp = if (sensitive) local.androidrelay.companion.clipboard.NativeClipboardBridge.writeSensitive(bounded)
                else local.androidrelay.companion.clipboard.BackgroundClipboard.write(bounded)
            if (privilegedTimestamp == null) {
                val offered = ClipData.newPlainText(local.androidrelay.companion.RelayIdentity.displayName, bounded)
                clipboard.setPrimaryClip(if (sensitive) ClipboardPrivacy.markSensitive(offered) else offered)
                dispatched = true
                pendingMacOrigin = ClipboardOriginFingerprint.Attempt(
                    ClipboardOriginFingerprint.digest(bounded), systemCopyAt, System.currentTimeMillis(), sensitive)
                val confirmed = clipboard.primaryClip
                if (confirmed == null)
                    return failedReadback(context, local.androidrelay.companion.relay.ClipboardApplyFailure.APP_READBACK_UNAVAILABLE)
                if (confirmed.itemCount != 1 || confirmed.getItemAt(0).text?.toString() != bounded)
                    return failedReadback(context, local.androidrelay.companion.relay.ClipboardApplyFailure.APP_READBACK_MISMATCH)
                if (sensitive && !ClipboardPrivacy.isSensitive(confirmed.description)) return MacWriteResult.UNVERIFIED
            }
            dispatched = true
            pendingMacOrigin = if (privilegedTimestamp == 0L) ClipboardOriginFingerprint.Attempt(
                ClipboardOriginFingerprint.digest(bounded), systemCopyAt, System.currentTimeMillis(), sensitive) else null
            val clipTimestamp = privilegedTimestamp?.let(ClipboardOriginFingerprint::saved)
                ?: clipboard.primaryClipDescription?.timestamp ?: 0
            val preferences = preferences(context)
            val nextRevision = preferences.getLong(KEY_REVISION, 0) + 1
            preferences.edit()
                .putLong(KEY_REVISION, nextRevision)
                .putBoolean(KEY_AVAILABLE, false)
                .remove(KEY_TEXT)
                .putString(KEY_SOURCE, SOURCE_MAC)
                .putInt(KEY_CHARACTER_COUNT, bounded.length)
                .putLong(KEY_UPDATED_AT, System.currentTimeMillis())
                .putLong(KEY_MAC_CLIP_TIMESTAMP, clipTimestamp)
                .apply {
                    if (sensitive) remove(KEY_MAC_CLIP_DIGEST)
                    else putString(KEY_MAC_CLIP_DIGEST, ClipboardOriginFingerprint.digest(bounded))
                }
                .commit().let { if (it) MacWriteResult.APPLIED else MacWriteResult.UNVERIFIED }
        } catch (_: SecurityException) {
            if (dispatched) MacWriteResult.UNVERIFIED else MacWriteResult.FAILED
        }
    }

    @Synchronized fun isMacOrigin(context: Context, text: String, timestamp: Long): Boolean {
        val prefs = preferences(context)
        val candidate = pendingMacOrigin
        val now = System.currentTimeMillis()
        if (candidate?.matches(text, timestamp, now) == true) {
            if (timestamp > 0) {
                pendingMacOrigin = null
                prefs.edit().putLong(KEY_MAC_CLIP_TIMESTAMP, timestamp).apply {
                    if (candidate.sensitive) remove(KEY_MAC_CLIP_DIGEST)
                    else putString(KEY_MAC_CLIP_DIGEST, candidate.digest)
                }.apply()
            }
            return true
        }
        if (candidate != null && (ClipboardPendingLifetime.expired(candidate.createdAt, now) ||
                text.isNotEmpty() && (timestamp <= 0 || timestamp > candidate.previousTimestamp))) {
            pendingMacOrigin = null
        }
        val saved = prefs.getLong(KEY_MAC_CLIP_TIMESTAMP, 0)
        val digest = prefs.getString(KEY_MAC_CLIP_DIGEST, "").orEmpty()
        val matches = ClipboardOriginFingerprint.matches(saved, timestamp, digest, text)
        if (!matches && text.isNotEmpty() && digest.isNotEmpty() && pendingMacOrigin == null &&
            (timestamp <= 0 || timestamp > saved)) {
            val edit = prefs.edit().remove(KEY_MAC_CLIP_DIGEST)
            if (saved <= 0) edit.remove(KEY_MAC_CLIP_TIMESTAMP)
            edit.apply()
        }
        return matches
    }

    fun currentIsLastFromMac(context: Context): Boolean {
        return try {
            val clipboard = context.getSystemService(ClipboardManager::class.java)
            val description = clipboard.primaryClipDescription
            val currentTimestamp = description?.timestamp ?: 0
            val pending = synchronized(this) { pendingMacOrigin }
            ClipboardOriginFingerprint.matchesCurrent(preferences(context).getLong(KEY_MAC_CLIP_TIMESTAMP, 0),
                currentTimestamp, pending, System.currentTimeMillis()) {
                if (ClipboardPrivacy.isSensitive(description)) return@matchesCurrent false
                val clip = clipboard.primaryClip
                if (ClipboardPrivacy.isSensitive(clip?.description)) return@matchesCurrent false
                if (local.androidrelay.companion.clipboard.ReceivedClipboardProvider.isReceived(
                        clip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.uri)) return@matchesCurrent true
                val currentText = clip
                    ?.takeIf { it.itemCount > 0 }
                    ?.getItemAt(0)
                    ?.coerceToText(context)
                    ?.toString()
                    .orEmpty()
                isMacOrigin(context, currentText, currentTimestamp)
            }
        } catch (_: SecurityException) {
            false
        }
    }

    @Synchronized
    fun acknowledge(context: Context, revision: Long): Boolean {
        val preferences = preferences(context)
        if (revision != preferences.getLong(KEY_REVISION, -1) || !preferences.getBoolean(KEY_AVAILABLE, false)) {
            return false
        }
        return preferences.edit()
            .putBoolean(KEY_AVAILABLE, false)
            .remove(KEY_TEXT)
            .commit()
    }

    @Synchronized
    fun snapshot(context: Context): JSONObject {
        expire(context)
        val preferences = preferences(context)
        val available = preferences.getBoolean(KEY_AVAILABLE, false)
        return JSONObject()
            .put("schemaVersion", 1)
            .put("revision", preferences.getLong(KEY_REVISION, 0))
            .put("available", available)
            .put("text", if (available) preferences.getString(KEY_TEXT, "") else JSONObject.NULL)
            .put("source", preferences.getString(KEY_SOURCE, null) ?: JSONObject.NULL)
            .put("updatedAtEpochMilliseconds", preferences.getLong(KEY_UPDATED_AT, 0).takeIf { it > 0 } ?: JSONObject.NULL)
    }

    fun revision(context: Context): Long = preferences(context).getLong(KEY_REVISION, 0)

    @Synchronized fun expire(context: Context, now: Long = System.currentTimeMillis()): Boolean {
        val prefs = preferences(context)
        if (!prefs.getBoolean(KEY_AVAILABLE, false) ||
            !ClipboardPendingLifetime.expired(prefs.getLong(KEY_UPDATED_AT, 0), now)) return false
        check(prefs.edit().putBoolean(KEY_AVAILABLE, false).remove(KEY_TEXT)
            .putInt(KEY_CHARACTER_COUNT, 0).commit()) { "clipboard_storage_failed" }
        return true
    }

    @Synchronized fun clear(context: Context) {
        check(preferences(context).edit().putBoolean(KEY_AVAILABLE, false).remove(KEY_TEXT)
            .putInt(KEY_CHARACTER_COUNT, 0).commit()) { "clipboard_storage_failed" }
    }

    fun statusLabel(context: Context): String {
        val preferences = preferences(context)
        val count = preferences.getInt(KEY_CHARACTER_COUNT, 0)
        return when {
            preferences.getBoolean(KEY_AVAILABLE, false) -> UiText.format("{0}자, Mac 수신 대기", count)
            preferences.getString(KEY_SOURCE, null) == SOURCE_MAC -> UiText.format("Mac에서 {0}자 수신", count)
            count > 0 -> UiText.format("{0}자, Mac 수신 완료", count)
            else -> UiText.text("없음")
        }
    }

    private fun preferences(context: Context) =
        context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)

    private const val PREFERENCES = "clipboard_bridge"
    private const val KEY_REVISION = "revision"
    private const val KEY_AVAILABLE = "available"
    private const val KEY_TEXT = "text"
    private const val KEY_SOURCE = "source"
    private const val KEY_CHARACTER_COUNT = "character_count"
    private const val KEY_UPDATED_AT = "updated_at"
    private const val KEY_MAC_CLIP_TIMESTAMP = "mac_clip_timestamp"
    private const val KEY_MAC_CLIP_DIGEST = "mac_clip_digest"
    private const val SOURCE_MAC = "mac"
    private const val SOURCE_ANDROID = "android"
    private const val KEY_LAST_IMAGE = "last_received_image"
}
