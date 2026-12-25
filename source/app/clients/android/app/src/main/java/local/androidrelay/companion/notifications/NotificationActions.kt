package local.androidrelay.companion.notifications

import android.app.Notification
import android.app.ActivityOptions
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.Build
import android.service.notification.StatusBarNotification
import org.json.JSONArray
import org.json.JSONObject
import local.androidrelay.companion.protocolv2.V2Bytes
import java.security.MessageDigest
import java.util.UUID

object NotificationActions {
    private val identities = NotificationActionIdentities<PendingIntent>()
    private data class Available(val id: String, val kind: String, val intent: PendingIntent,
        val inputs: Array<RemoteInput> = emptyArray(), val title: String? = null, val stableConversation: Boolean = false)
    fun kind(semantic: Int, title: String, freeFormReply: Boolean): String? = when {
        freeFormReply -> "reply"
        semantic == Notification.Action.SEMANTIC_ACTION_MARK_AS_READ -> "markRead"
        title.isNotBlank() -> "action"
        else -> null
    }
    private fun available(value: StatusBarNotification): List<Available> {
        val revision = NotificationMetadata.fields(value).logicalRevision.toLong()
        val selected = value.notification.actions.orEmpty().asSequence().mapIndexedNotNull { index, action ->
            val inputs = action.remoteInputs.orEmpty().filter { it.allowFreeFormInput }
            if (inputs.isEmpty() && action.remoteInputs.orEmpty().isNotEmpty()) return@mapIndexedNotNull null
            val kind = kind(action.semanticAction, action.title?.toString().orEmpty(), inputs.isNotEmpty())
                ?: return@mapIndexedNotNull null
            if (action.actionIntent == null) return@mapIndexedNotNull null
            Triple(index, action, kind)
        }.take(4).toList()
        identities.retainRoles(value.key, selected.map { "action:${it.first}" }.toSet() +
            if (value.notification.contentIntent != null) setOf("content") else emptySet())
        val conversation = value.notification.shortcutId?.takeIf { it.isNotEmpty() }
        return buildList {
            value.notification.contentIntent?.let { intent ->
                add(Available(identities.id(value.key, revision, "content", intent, stableScope = conversation), "open", intent, stableConversation = conversation != null))
            }
            for ((index, action, kind) in selected) {
                val inputs = action.remoteInputs.orEmpty().filter { it.allowFreeFormInput }
                val title = action.title?.toString()?.take(160)
                val identity = identities.id(value.key, revision, "action:$index", action.actionIntent,
                    kind + "\u0000" + title.orEmpty() + "\u0000" + inputs.joinToString { it.resultKey },
                    stableScope = conversation.takeIf { kind == "reply" })
                add(Available(identity, kind, action.actionIntent, inputs.toTypedArray(), title, conversation != null && kind == "reply"))
            }
        }
    }
    data class Target(val intent: PendingIntent, val kind: String, val title: String?, val inputs: List<String>, val shortcut: String?)
    fun describe(value: StatusBarNotification, targets: MutableList<Target>? = null): JSONArray = JSONArray().apply {
        available(value).forEach {
            targets?.add(Target(it.intent, it.kind, it.title, it.inputs.map { input -> input.resultKey }, value.notification.shortcutId))
            put(JSONObject().put("id", it.id).put("kind", it.kind).put("title", it.title ?: JSONObject.NULL))
        }
    }
    @Synchronized fun perform(context: Context, p: JSONObject, fieldsV2: Boolean = false,
        lookup: () -> StatusBarNotification?, afterOpen: (StatusBarNotification) -> Unit): JSONObject {
        val requestID = p.getString("requestID")
        require(UUID.fromString(requestID).toString().equals(requestID, true))
        val text = p.optString("text")
        val fingerprint = hash(p.getString("id") + "\u0000" + p.getString("actionID") + "\u0000" + text)
        val notificationID = p.getString("id")
        val logicalRevision = p.optString("logicalRevision", "0")
        fun result(state: String): JSONObject = if (fieldsV2) JSONObject(
            local.androidrelay.companion.protocolv2.V2NotificationActionReceipt(requestID = requestID,
                notificationID = notificationID, logicalRevision = logicalRevision,
                state = local.androidrelay.companion.protocolv2.V2ActionReceiptState.fromWire(state)).toMap())
            else receipt(requestID, if (state == "submitted") "requested" else state)
        val legacy = context.getSharedPreferences("notification-action-receipts.v1", Context.MODE_PRIVATE).getString(requestID, null)
        if (legacy != null) {
            check(legacy == fingerprint) { "stale_action" }
            return result("unknown")
        }
        val receipts = context.getSharedPreferences("notification-action-receipts.v2", Context.MODE_PRIVATE)
        val binding = fingerprint + "\u0000" + logicalRevision + "\u0000" + p.optString("sourceEpoch")
        return NotificationOperationJournal.forPreferences(receipts).execute(requestID, binding, result("unknown"),
            queryOnly = p.optBoolean("queryOnly"), validate = {
                require(text.isEmpty() || (text.isNotBlank() && text.toByteArray().size <= 16_000))
            }) {
            val notification = lookup()?.takeIf(NotificationMetadata::eligible) ?: return@execute result("failed")
            val action = available(notification).firstOrNull { it.id == p.getString("actionID") } ?: return@execute result("failed")
            if ((action.kind == "reply") != text.isNotEmpty()) return@execute result("failed")
            if (fieldsV2 && p.optString("sourceEpoch") != local.androidrelay.companion.relay.RelayObservations.publisher.sourceEpoch)
                return@execute result("failed")
            if (fieldsV2 && NotificationMetadata.fields(notification).logicalRevision != logicalRevision && !action.stableConversation)
                return@execute result("failed")
            val fillIn = if (action.kind == "reply") Intent().also { intent ->
                val inputs = action.inputs
                val results = Bundle().apply { inputs.forEach { putCharSequence(it.resultKey, text) } }
                RemoteInput.addResultsToIntent(inputs, intent, results)
                RemoteInput.setResultsSource(intent, RemoteInput.SOURCE_FREE_FORM_INPUT)
            } else null
            val options = if (Build.VERSION.SDK_INT >= 34 && action.intent.isActivity) {
                ActivityOptions.makeBasic().setPendingIntentBackgroundActivityStartMode(
                    ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED).toBundle()
            } else null
            try { action.intent.send(context, 0, fillIn, null, null, null, options) }
            catch (_: PendingIntent.CanceledException) { return@execute result("failed") }
            catch (_: Exception) { return@execute result("unknown") }
            if (action.kind == "open") runCatching { afterOpen(notification) }
            result("submitted")
        }
    }
    fun sameOpenAction(first: StatusBarNotification, second: StatusBarNotification): Boolean =
        first.key == second.key && first.postTime == second.postTime &&
            first.notification.contentIntent?.let { it == second.notification.contentIntent } == true
    fun retain(keys: Set<String>) = identities.retain(keys)
    fun forget(key: String) = identities.forget(key)
    fun clear() = identities.clear()
    private fun receipt(id: String, state: String) = JSONObject().put("id", id).put("offset", 0).put("state", state)
    private fun hash(text: String) = V2Bytes.hex(MessageDigest.getInstance("SHA-256").digest(text.toByteArray()))
}
