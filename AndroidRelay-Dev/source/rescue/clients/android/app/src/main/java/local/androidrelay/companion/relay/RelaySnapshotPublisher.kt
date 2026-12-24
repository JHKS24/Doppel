package local.androidrelay.companion.relay

import local.androidrelay.companion.product.dispatchMessagesV2

import android.content.Context
import local.androidrelay.companion.device.CallHistoryReader
import local.androidrelay.companion.messages.MessageStoreReader
import local.androidrelay.companion.notifications.NotificationSnapshotReader
import local.androidrelay.companion.product.*
import local.androidrelay.companion.protocolv2.*
import org.json.JSONObject

class RelaySnapshotPublisher(private val context: Context, private val configuration: RelayConfiguration,
    private val api: ProductAPI = ProductAPI(context)) {
    private val revisions = RelaySnapshotRevisions()
    private val pass = RelayPublicationPass { domain, code -> RelayPublicationHealth.failed(domain, code) }
    fun publishCall(client: RelayWebSocketClient, event: V2Event) {
        if (!ProductSettings(context).allows("calls") || !client.canPublishObservations) return
        val observation = RelayObservations.publisher.delivery(event.observation, android.os.SystemClock.elapsedRealtime(), false)
        val capabilities = client.session?.channel?.negotiatedCapabilities.orEmpty()
        val projected = event.forCapabilities(capabilities)
        val payload = local.androidrelay.companion.messages.PhoneNumberIdentity.augment(context, "callState", JSONObject(projected.payload), capabilities)
        client.sendV2(projected.copy(observation = observation, payload = ProductJSON.objectValue(payload)),
            V2RecordKind.EVENT, RelaySendPriority.EVENT)
    }
    internal fun followCallRoute(client: RelayWebSocketClient, queue: (() -> Unit) -> Unit,
        read: () -> V2Event = { RelayCallStateReader.observe(context) }): (() -> Unit)? {
        fun announce() = queue {
            if (ProductSettings(context).allows("calls"))
                RelayPublicationPass(RelayPublicationHealth::failed).run(V2Domain.CALLS) { publishCall(client, read()) }
        }
        announce()
        return client.session?.onRouteChange { if (client.canPublishObservations) announce() }
    }
    @Synchronized internal fun publishChanges(client: RelayWebSocketClient, force: Boolean = false,
        acknowledged: Map<String, String>? = null, refreshPassive: Boolean = false,
        send: ((ByteArray, String) -> Boolean)? = null) {
        if (!client.canPublishObservations) return
        val authority = client.session ?: return
        val capabilities = authority.channel.negotiatedCapabilities.toSet()
        val deliver = send ?: { bytes: ByteArray, key: String ->
            client.sendV2Bytes(bytes, V2RecordKind.SNAPSHOT, RelaySendPriority.SNAPSHOT, key, authority)
        }
        val settings = ProductSettings(context)
        fun permission(vararg names: String) = names.joinToString("") {
            if (context.checkSelfPermission(it) == android.content.pm.PackageManager.PERMISSION_GRANTED) "1" else "0"
        }
        val access = mapOf(
            "status" to RelayPhoneSessions.primaryRevision.toString(),
            "clipboard" to RelayPhoneSessions.primaryRevision.toString(),
            "calls" to permission(android.Manifest.permission.READ_CALL_LOG, android.Manifest.permission.READ_PHONE_STATE,
                android.Manifest.permission.READ_CONTACTS),
            "messages" to permission(android.Manifest.permission.READ_SMS, android.Manifest.permission.READ_CONTACTS),
            "notifications" to (if (settings.allows("notifications") &&
                runCatching { ProductPermissions.hasNotificationAccess(context) }.getOrDefault(false)) "1" else "0") + ":" +
                local.androidrelay.companion.notifications.NotificationListenerHealth.state.wire + ":" +
                local.androidrelay.companion.notifications.NotificationPrivacySettings.generation + ":" +
                RelayPhoneSessions.isPrimary(authority))
        for (kind in listOf("calls", "messages", "notifications", "clipboard")) {
            if (!settings.allows(kind) || (kind == "notifications" && settings.notificationUpdatesPaused)) revisions.forget(kind)
        }
        fun publish(domain: V2Domain, key: String, revision: String, read: () -> JSONObject) {
            val observedDomain = domain in listOf(V2Domain.MESSAGES, V2Domain.CONTACTS, V2Domain.CALLS)
            val observerGeneration = if (observedDomain) RelayObserverHealth.providerGeneration(domain) else 0
            val reliable = !observedDomain || RelayObserverHealth.providerHealthy(domain)
            val scopedRevision = revision + ":" + (access[key] ?: "") + ":" + observerGeneration
            if (!revisions.requires(key, scopedRevision, force, acknowledged)) return
            revisions.attempted(key, scopedRevision)
            val published = pass.run(domain) {
                val observation = RelayObservations.begin(domain)
                val value = read().put("relayRevision", revisions.token(scopedRevision))
                local.androidrelay.companion.messages.PhoneNumberIdentity.augment(context,
                    if (key == "messages") "threads" else key, value, capabilities)
                val payload = ProductJSON.objectValue(value)
                val cached = observedDomain && (!reliable || !RelayObserverHealth.providerHealthy(domain) ||
                    observerGeneration != RelayObserverHealth.providerGeneration(domain))
                val snapshot = RelayObservations.snapshot(observation, payload, cached)
                val bytes = V2JSON.encode(snapshot)
                require(bytes.size <= V2JSON.MAXIMUM_BYTES - 32) { "size" }
                if (domain in listOf(V2Domain.CALLS, V2Domain.MESSAGES, V2Domain.NOTIFICATIONS) &&
                    (!client.canPublishObservations || !settings.allows(key) ||
                        (key == "notifications" && settings.notificationUpdatesPaused))) {
                    revisions.forget(key); return@run
                }
                if (deliver(bytes, key)) {
                    revisions.delivered(key, scopedRevision, fresh = !cached)
                    if (domain == V2Domain.DEVICE) ProductReadMetrics.relayStatusSends.incrementAndGet()
                    if (domain == V2Domain.NOTIFICATIONS) ProductReadMetrics.relayNotificationSends.incrementAndGet()
                } else revisions.forget(key)
            }
            if (!published) revisions.failed(key)
        }
        publish(V2Domain.DEVICE, "status", ProductSignals.revision().toString()) {
            val recipientAdb = if (RelayPhoneSessions.isCurrent(authority))
                runCatching { api.platform.phoneAdbState(configuration.pairingID) }.getOrDefault(false to false) else false to false
            api.platform.readStatus(refreshPassive, recipientAdb, includeBluetooth = "bluetoothAudioV2" !in capabilities).apply {
            api.augmentStatusV2(this, authority.channel)
            put("internetRelay", ProductInternetRelay.recipient(context, configuration.pairingID, configuration))
            api.augmentRecipientShellStatus(this, configuration.pairingID, recipientAdb) { RelayPhoneSessions.isCurrent(authority) }
            api.augmentHelperStatusV2(this, configuration.pairingID) { RelayPhoneSessions.isCurrent(authority) }
            if ("notificationFieldsV2" in capabilities)
                put("notificationListenerHealth", local.androidrelay.companion.notifications.NotificationListenerHealth.state.wire)
        } }
        if (settings.allows("calls")) publish(V2Domain.CALLS, "calls", ProductSignals.callRevision().toString()) { CallHistoryReader.snapshot(context) }
        if (settings.allows("messages")) publish(V2Domain.MESSAGES, "messages", ProductSignals.messageRevision().toString()) {
            if ("messageFieldsV2" in capabilities)
                api.dispatchMessagesV2("threads", org.json.JSONObject(),
                    "pagedLists" in capabilities,
                    "mmsLimitsV2" in capabilities,
                    java.util.UUID.randomUUID().toString(), { id, cancel -> authority.registerProviderReadOnRoute(id, client.routeID, cancel) })
            else MessageStoreReader.threads(context)
        }
        if (settings.allows("notifications") && !settings.notificationUpdatesPaused)
            publish(V2Domain.NOTIFICATIONS, "notifications", ProductSignals.notificationRevision().toString()) { NotificationSnapshotReader.read("notificationFieldsV2" in capabilities,
                "pagedLists" in capabilities) }
        if (RelayPhoneSessions.isPrimary(authority) && settings.allows("clipboard")) try {
            val clip = local.androidrelay.companion.bridge.ClipboardBridgeStore.snapshot(context)
            if (clip.optBoolean("available")) publish(V2Domain.CLIPBOARD, "clipboard", clip.getLong("revision").toString()) {
                JSONObject().put("text", clip.getString("text")).put("revision", clip.getLong("revision"))
                    .put("createdAtMilliseconds", clip.getLong("updatedAtEpochMilliseconds"))
            } else RelayPublicationHealth.recovered(V2Domain.CLIPBOARD)
        } catch (error: Exception) { RelayPublicationHealth.failed(V2Domain.CLIPBOARD, ProductAPI.v2Failure(error)) }
    }
}

internal class RelayPublicationPass(private val failure: (V2Domain, V2ErrorCode) -> Unit) {
    fun run(domain: V2Domain, publish: () -> Unit): Boolean = try {
        publish(); RelayPublicationHealth.recovered(domain); true
    } catch (error: Exception) { failure(domain, ProductAPI.v2Failure(error)); false }
}
object RelayPublicationHealth {
    private val failures = java.util.concurrent.ConcurrentHashMap<V2Domain, V2ErrorCode>()
    fun failed(domain: V2Domain, code: V2ErrorCode) {
        if (failures.put(domain, code) != code) ProductSignals.changed()
    }
    fun recovered(domain: V2Domain) { if (failures.remove(domain) != null) ProductSignals.changed() }
    fun json(): JSONObject = JSONObject().apply { failures.forEach { (domain, code) -> put(domain.wire, code.wire) } }
}
