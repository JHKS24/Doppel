package local.androidrelay.companion.notifications

import android.app.ActivityManager
import android.app.ActivityOptions
import android.app.Notification
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.Build
import android.service.notification.StatusBarNotification
import org.json.JSONArray
import org.json.JSONObject
import local.androidrelay.companion.adb.DebuggingPause
import local.androidrelay.companion.protocolv2.V2Bytes
import java.security.MessageDigest
import java.util.UUID

object NotificationActions {
    private const val MAX_ACTIONS = 20
    private val identities = NotificationActionIdentities<PendingIntent>(10_000 * MAX_ACTIONS)
    private data class Available(val id: String, val kind: String, val intent: PendingIntent,
        val inputs: Array<RemoteInput> = emptyArray(), val title: String? = null, val stableConversation: Boolean = false)
    private data class Selected(val index: Int, val action: Notification.Action, val kind: String, val inputs: List<RemoteInput>)
    private val readTitles = setOf("읽음", "읽음으로 표시", "읽음 표시", "읽음 처리", "mark as read", "mark read")
    fun kind(semantic: Int, title: String, freeFormReply: Boolean): String? = when {
        freeFormReply -> "reply"
        semantic == Notification.Action.SEMANTIC_ACTION_MARK_AS_READ ||
            semantic == Notification.Action.SEMANTIC_ACTION_NONE && title.trim().lowercase(java.util.Locale.ROOT) in readTitles -> "markRead"
        title.isNotBlank() -> "action"
        else -> null
    }
    private fun available(value: StatusBarNotification): List<Available> {
        val revision = NotificationMetadata.fields(value).logicalRevision.toLong()
        val incoming = NotificationMetadata.incomingRevision(value.key, revision.toString())?.toLong()
        val content = value.notification.contentIntent
        val contentRoles = if (content != null) setOf(NotificationActionIdentities.Role.Position("content")) else emptySet()
        val selected = value.notification.actions.orEmpty().asSequence().mapIndexedNotNull { index, action ->
            val inputs = action.remoteInputs.orEmpty().filter { it.allowFreeFormInput }
            if (inputs.isEmpty() && action.remoteInputs.orEmpty().isNotEmpty()) return@mapIndexedNotNull null
            val kind = kind(action.semanticAction, action.title?.toString().orEmpty(), inputs.isNotEmpty())
                ?: return@mapIndexedNotNull null
            if (action.actionIntent == null) return@mapIndexedNotNull null
            Selected(index, action, kind, inputs)
        }.take(MAX_ACTIONS - contentRoles.size).toList()
        val conversation = value.notification.shortcutId?.takeIf { it.isNotEmpty() }
        identities.retainRoles(value.key, selected.map { (index, action, kind, inputs) ->
            identities.buttonRole(index, action.actionIntent, kind, inputs.map { it.resultKey }, conversation)
        }.toSet() + contentRoles)
        return buildList {
            content?.let { intent ->
                add(Available(identities.id(value.key, revision, "content", intent, stableScope = conversation), "open", intent, stableConversation = conversation != null))
            }
            for ((index, action, kind, inputs) in selected) {
                val title = action.title?.toString()?.take(160)
                val identity = identities.buttonID(value.key, revision, incoming, index, action.actionIntent,
                    kind, title, inputs.map { it.resultKey }, conversation)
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
            if (fieldsV2 && !action.stableConversation) {
                val current = NotificationMetadata.fields(notification).logicalRevision
                if (current != logicalRevision) {
                    val incoming = NotificationMetadata.incomingRevision(notification.key, current)
                    if (action.kind == "reply" || action.kind == "open" || incoming == null ||
                        logicalRevision.toLong() !in incoming.toLong()..current.toLong()) return@execute result("failed")
                }
            }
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
            if (action.kind == "open" && opens(context, action.intent)) runCatching { afterOpen(notification) }
            result("submitted")
        }
    }
    private fun opens(context: Context, intent: PendingIntent): Boolean = NotificationDismissalPolicy.opens(
        screen = Build.VERSION.SDK_INT < 31 || intent.isActivity,
        foreground = ActivityManager.RunningAppProcessInfo().also(ActivityManager::getMyMemoryState).importance ==
            ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND) { DebuggingPause.serviceOn(context) }
    fun sameOpenAction(first: StatusBarNotification, second: StatusBarNotification): Boolean =
        first.key == second.key && first.postTime == second.postTime &&
            first.notification.contentIntent?.let { it == second.notification.contentIntent } == true
    fun retain(keys: Set<String>) = identities.retain(keys)
    fun forget(key: String) = identities.forget(key)
    fun clear() = identities.clear()
    private fun receipt(id: String, state: String) = JSONObject().put("id", id).put("offset", 0).put("state", state)
    private fun hash(text: String) = V2Bytes.hex(MessageDigest.getInstance("SHA-256").digest(text.toByteArray()))
}
