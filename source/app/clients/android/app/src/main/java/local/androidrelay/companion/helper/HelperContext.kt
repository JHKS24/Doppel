package local.androidrelay.companion.helper

import android.content.Context
import android.os.Build
import android.os.SystemClock
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import local.androidrelay.companion.adb.ConnectionDebugging
import local.androidrelay.companion.adb.OnDeviceAdb
import local.androidrelay.companion.adb.WirelessAdbBootSettings
import local.androidrelay.companion.adb.WirelessAdbBootRecovery
import local.androidrelay.companion.notifications.RelayNotificationListenerService
import local.androidrelay.companion.product.ContentSyncPolicy
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.relay.RelayConfigurationStore
import local.androidrelay.companion.relay.RelayEventObserver
import local.androidrelay.companion.relay.RelayFailureDiagnostics
import local.androidrelay.companion.relay.RelayPhoneSessions
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.RandomAccessFile
import java.time.Instant
import java.time.ZoneId
import kotlin.coroutines.resume

internal class PhoneHelperBackend(context: Context, private val rules: HelperRules, private val installation: String, private val codes: HelperCodeTable) : HelperBackend {
    private val app = context.applicationContext
    private val settings = ProductSettings(app)
    private var events = emptyList<JSONObject>()
    private var coverage = JSONObject()
    private val actions = ArrayDeque<JSONObject>()
    var peerContext: (suspend (HelperTarget, Long, Long, Long) -> JSONObject)? = null
    override fun noteAction(id: String, at: Long) = synchronized(actions) { actions.addLast(obj("id" to id, "atUtcMs" to at.toString())); while (actions.size > 5) actions.removeFirst() }
    private fun requireTarget(target: HelperTarget) {
        if ((RelayConfigurationStore.primaryPairingID(app) ?: "") != target.peerBinding) throw HelperFailure(HelperError.WRONG_PEER)
    }
    override suspend fun context(invocation: HelperInvocation, window: String) = collectLocal(invocation, window, includePeer = true)
    suspend fun collectLocal(invocation: HelperInvocation, window: String, includePeer: Boolean = false, requestedBounds: Pair<Long, Long>? = null): HelperContext {
        requireTarget(invocation.target)
        val now = requestedBounds?.second ?: System.currentTimeMillis(); val start = requestedBounds?.first ?: window(window, now).first
        val raw = if(invocation.trigger=="helperSettings") null else withContext(Dispatchers.IO) {
            RelayFailureDiagnostics.install(app.filesDir); RelayFailureDiagnostics.helperSnapshot()
        }
        val decoded = if(raw==null) emptyList<JSONObject>() to obj("requestedStart" to start.toString(),"requestedEnd" to now.toString(),
            "oldestKnownUtcMs" to null,"overwrittenCount" to 0,"timeQuality" to "uncertain","truncated" to false)
        else withContext(Dispatchers.Default) {decode(raw,start,now,codes)}
        if (includePeer) { events = decoded.first; coverage = decoded.second }
        val bundles = linkedMapOf<String, SettingBundle>()
        rules.actions.filter { it.getString("owner") == "phone" && it.getString("kind") == "setting" }.flatMap { it.getJSONArray("groups").values().map { it as String } }.distinct().forEach { group ->
            runCatching { snapshot(group, invocation.target) }.getOrNull()?.let { bundles[group] = it }
        }
        val live = liveness(invocation.target)
        val state = withContext(Dispatchers.Main.immediate) { doppState(obj("phase" to when { settings.off -> "OFF"; !settings.connectionEnabled -> "DISCONNECTED"; !settings.connected -> "PAUSED"; live.live -> "CONNECTED"; else -> "WAITING" },
            "activeRoutes" to JSONArray(RelayPhoneSessions.helperLiveKinds(invocation.target.peerBinding)), "peerLive" to live.live, "connectionIntended" to live.intended,
            "pausedUntilUtcMs" to settings.pausedUntil.toString(), "offUntilUtcMs" to settings.offUntil.toString(), "mobileData" to settings.mobileDataEnabled,
            "usbDebugging" to ConnectionDebugging.usbEnabled(app), "wirelessDebugging" to ConnectionDebugging.wirelessEnabled(app),
            "requestedUSB" to ConnectionDebugging.helperSnapshot(app).requestedUSB, "requestedWireless" to ConnectionDebugging.helperSnapshot(app).requestedWireless,
            "developerMode" to (android.provider.Settings.Global.getInt(app.contentResolver, android.provider.Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, 0) == 1),
            "debugWriteGranted" to (app.checkSelfPermission(android.Manifest.permission.WRITE_SECURE_SETTINGS) == android.content.pm.PackageManager.PERMISSION_GRANTED),
            "paired" to (RelayConfigurationStore.primaryPairingID(app) != null), "notificationAccess" to local.androidrelay.companion.product.ProductPermissions.hasNotificationAccess(app), "notificationFeatureEnabled" to settings.enabled("notifications"),
            "shellReady" to OnDeviceAdb.isReady(app), "notificationsConnected" to RelayNotificationListenerService.isConnected()),
            receiving = local.androidrelay.companion.product.DoppReminders.book(app).enabled,
            allowed = app.getSystemService(android.app.NotificationManager::class.java)?.areNotificationsEnabled() == true,
            canShow = local.androidrelay.companion.product.DoppAlert.blocked(app) == null) }
        val guard = withContext(Dispatchers.IO) {
            guardSnapshot(app.filesDir)
        }
        val known = linkedMapOf(installation to "기기")
        if (invocation.target.peerBinding.isNotEmpty()) known[invocation.target.peerBinding] = "기기"
        Regex("(?:[A-Za-z_$][A-Za-z0-9_$]*\\.){2,}[A-Za-z_$][A-Za-z0-9_$]*").findAll(guard.toString()).forEach { known[it.value] = "창" }
        val peer = peerSnapshot(includePeer,now) { peerContext?.invoke(invocation.target,start,now,2_000) }
        peer.stringOrNull("installation")?.let { known[it] = "기기" }
        val payload = obj("header" to obj("appVersion" to app.packageManager.getPackageInfo(app.packageName, 0).versionName, "osVersion" to Build.VERSION.RELEASE,
            "deviceModel" to Build.MODEL, "source" to "phone", "observedAtUtcMs" to now.toString(), "localTime" to Instant.ofEpochMilli(now).atZone(ZoneId.systemDefault()).toString()),
            "invocation" to obj("screenID" to invocation.screenID, "trigger" to invocation.trigger, "errorCode" to invocation.errorCode, "atUtcMs" to invocation.atUtcMs),
            "state" to state, "settings" to JSONArray(bundles.values.map { it.json().put("differsFromDefault",differsFromDefault(it) ?: JSONObject.NULL) }), "recentActions" to JSONArray(synchronized(actions) { actions.toList() }),
            "events" to JSONArray(decoded.first), "aggregate" to (raw?.getJSONArray("pending") ?: JSONArray()), "coverage" to decoded.second, "guard" to guard, "peer" to peer)
        return HelperContext(payload, bundles, (decoded.first + (peer.optJSONArray("events")?.values()?.map { it as JSONObject } ?: emptyList())).map { it.getString("id") }.toSet(), known)
    }
    override suspend fun read(call: ValidatedReadCall, target: HelperTarget): JSONObject {
        requireTarget(target)
        return when (call.name) {
            "read_events" -> readEvents(events, coverage, call.arguments)
            "get_settings" -> obj("ok" to true, "settings" to JSONArray(call.arguments.getJSONArray("ids").values().map { id ->
                val action = rules.action(id as String); val group = action.getJSONArray("groups").getString(0)
                val bundle = runCatching { snapshot(group, target) }.getOrNull()
                obj("id" to id, "groupID" to group, "applicable" to (bundle != null), "value" to bundle?.values, "domain" to action.getJSONObject("valueSchema"))
            }))
            "peer_status" -> withTimeoutOrNull(call.timeoutMs) { peerContext?.invoke(target, coverage.uint("requestedStart"), coverage.uint("requestedEnd"),call.timeoutMs) } ?: obj("ok" to false, "reason" to "peerUnavailable")
            "run_check" -> withContext(Dispatchers.Main.immediate) {
                val check = call.arguments.getString("check_id")
                val value = when (check) {
                    "shell_readiness" -> OnDeviceAdb.isReady(app)
                    "debugging_state" -> ConnectionDebugging.anyEnabled(app)
                    "relay_state" -> RelayPhoneSessions.helperLiveKinds(target.peerBinding).any { it.startsWith("RELAY_") }
                    "mac_controls" -> local.androidrelay.companion.maccontrol.MacControlClient.helperStatus()
                    else -> throw HelperFailure(HelperError.UNSUPPORTED)
                }
                obj("ok" to true, "check" to check, "value" to value, "observedAtUtcMs" to System.currentTimeMillis().toString())
            }
            else -> throw HelperFailure(HelperError.UNSUPPORTED)
        }
    }
    override suspend fun snapshot(group: String, target: HelperTarget): SettingBundle = withContext(Dispatchers.Main.immediate) {
        requireTarget(target)
        when (group) {
            "phone.debugging" -> debugBundle(ConnectionDebugging.helperSnapshot(app))
            "phone.contentSync" -> contentBundle(settings.contentSyncPolicy)
            "phone.mobileData" -> SettingBundle(group, obj("value" to settings.mobileDataEnabled))
            "phone.pauseNotificationsOnCellular" -> SettingBundle(group, obj("value" to settings.pauseNotificationsOnCellular))
            "phone.wirelessRestoreOnBoot" -> withContext(Dispatchers.IO) { bootBundle(WirelessAdbBootSettings.helperSnapshot(app, target.peerBinding)) }
            else -> throw HelperFailure(HelperError.UNSUPPORTED)
        }
    }
    override suspend fun intended(change: ValidatedChange, before: SettingBundle?): SettingBundle? {
        if (before == null) return null
        val value = before.values.copy()
        when (change.actionID) {
            "phone.usbDebugging", "phone.wirelessDebugging" -> {
                val usb = change.actionID == "phone.usbDebugging"
                value.put(if (usb) "usb" else "wireless", change.value).put("managed", true).put("managedValue", true)
                    .put("requestedUSB", if (usb) change.value else value.getBoolean("usb")).put("requestedWireless", if (!usb) change.value else value.getBoolean("wireless")).put("beforeStop", JSONObject.NULL)
            }
            "phone.contentSync" -> return SettingBundle(before.groupID, change.value as JSONObject, if (same(before.values, change.value)) before.ownerRevision else ((before.ownerRevision?.toLong() ?: 0) + 1).toString())
            "phone.wirelessRestoreOnBoot" -> return withContext(Dispatchers.IO) { bootBundle(WirelessAdbBootSettings.helperIntendedConsent(app, parseBoot(before), change.value as Boolean)) }
            else -> value.put("value", change.value)
        }
        return SettingBundle(before.groupID, value, before.ownerRevision)
    }
    override suspend fun apply(change: ValidatedChange, expected: SettingBundle?, operationId: String): ObservedChange = withContext(Dispatchers.Main.immediate) {
        requireTarget(change.target)
        if (expected != null && !snapshot(expected.groupID, change.target).matches(expected)) throw HelperFailure(HelperError.CONFLICT)
        when (change.actionID) {
            "phone.usbDebugging", "phone.wirelessDebugging" -> suspendCancellableCoroutine { c ->
                val accepted = ConnectionDebugging.helperApply(app, parseDebug(checkNotNull(expected)), change.value as Boolean,
                    if (change.actionID == "phone.usbDebugging") ConnectionDebugging.Scope.USB else ConnectionDebugging.Scope.WIRELESS, change.target.peerBinding) { actual, superseded ->
                    if (c.isActive) c.resume(ObservedChange(!debugBundle(actual).matches(expected), debugBundle(actual), if (superseded || actual.usb != actual.requestedUSB || actual.wireless != actual.requestedWireless) "partial" else "confirmed"))
                }
                if (!accepted && c.isActive) c.resume(ObservedChange(false, expected, "unknown"))
            }
            "phone.resume" -> {
                val before = connectionEffects()
                suspendCancellableCoroutine { c ->
                    settings.resume { result -> if (c.isActive) {
                        val after = connectionEffects()
                        c.resume(ObservedChange(!same(before, after), null, if (result["reason"] != null || result["superseded"] == true) "partial" else "confirmed",
                            effects = obj("before" to before, "after" to after, "debuggingChanged" to !same(before.get("debugging"), after.get("debugging")))))
                    } }
                }
            }
            "phone.turnOn" -> {
                val before = connectionEffects(); val started = settings.turnOn(); val after = connectionEffects()
                ObservedChange(started || !same(before, after), null, effects = obj("before" to before, "after" to after))
            }
            "phone.retryRelay" -> { val on = settings.connected; settings.retryRelayConnection(); ObservedChange(on, null, if (on) "confirmed" else "partial") }
            "phone.adbRecover" -> { OnDeviceAdb.recover(app, explicit = false, freshEvent = true); ObservedChange(true, null) }
            "phone.notificationRebind" -> ObservedChange(settings.helperNotificationRebind(), null)
            "phone.recheck" -> if (RelayEventObserver.reconcileNow()) ObservedChange(true, null) else throw HelperFailure(HelperError.UNAVAILABLE)
            else -> restore(checkNotNull(intended(change, expected)), checkNotNull(expected), operationId, change.target, false)
        }
    }
    override suspend fun restore(before: SettingBundle, expected: SettingBundle, operationId: String, target: HelperTarget, connectionRollback: Boolean): ObservedChange = withContext(Dispatchers.Main.immediate) {
        requireTarget(target)
        if (connectionRollback && (!settings.connected || RelayPhoneSessions.helperLiveKinds(target.peerBinding).isNotEmpty())) throw HelperFailure(HelperError.UNAVAILABLE)
        if (!snapshot(expected.groupID, target).matches(expected)) throw HelperFailure(HelperError.CONFLICT)
        val observed = when (before.groupID) {
            "phone.debugging" -> return@withContext suspendCancellableCoroutine { c ->
                ConnectionDebugging.helperRestore(app, parseDebug(before), parseDebug(expected), target.peerBinding) { actual, superseded ->
                    if (c.isActive) c.resume(ObservedChange(!debugBundle(actual).matches(expected), debugBundle(actual), if (superseded || actual != parseDebug(before)) "partial" else "confirmed"))
                }
            }
            "phone.contentSync" -> {
                val p = settings.contentSyncPolicy
                if (p.revision.toString() != expected.ownerRevision) throw HelperFailure(HelperError.CONFLICT)
                contentBundle(settings.helperContentSync(p, before.values.getBoolean("automatic"), before.values.getBoolean("cellular"), before.values.getBoolean("metered")))
            }
            "phone.mobileData" -> { settings.helperMobileData(expected.values.getBoolean("value"), before.values.getBoolean("value"), operationId); snapshot(before.groupID, target) }
            "phone.pauseNotificationsOnCellular" -> { settings.setPauseNotificationsOnCellular(before.values.getBoolean("value")); snapshot(before.groupID, target) }
            "phone.wirelessRestoreOnBoot" -> withContext(Dispatchers.IO) { bootBundle(WirelessAdbBootSettings.helperWrite(app, parseBoot(before), parseBoot(expected))) }
            else -> throw HelperFailure(HelperError.UNSUPPORTED)
        }
        ObservedChange(!observed.matches(expected), observed)
    }
    override suspend fun liveness(target: HelperTarget): HelperPeerLiveness = withContext(Dispatchers.Main.immediate) {
        val binding = RelayConfigurationStore.primaryPairingID(app) ?: ""
        val connection=RelayPhoneSessions.helperConnectionState(binding)
        HelperPeerLiveness(binding, connection?.evidence!=null, settings.connected, connection?.evidence, connection?.lossRevision ?: -1,connection?.ownerID)
    }
    override suspend fun verificationTransitionComplete(actionID:String,operationID:String,target:HelperTarget):Boolean = withContext(Dispatchers.Main.immediate) {
        requireTarget(target)
        actionID != "phone.mobileData" || settings.helperMobileDataTransitionComplete(operationID)
    }
    override suspend fun verify(check: String, target: HelperTarget): Boolean = withContext(Dispatchers.Main.immediate) {
        requireTarget(target)
        when (check) { "shell20" -> OnDeviceAdb.isReady(app); "notifications15" -> RelayNotificationListenerService.isConnected(); "debugging20" -> ConnectionDebugging.helperSnapshot(app).let { it.usb == it.requestedUSB && it.wireless == it.requestedWireless }; else -> liveness(target).live }
    }
    override suspend fun verificationAvailable(check:String,target:HelperTarget):Boolean = withContext(Dispatchers.Main.immediate) {
        requireTarget(target)
        when(check) {
            "connected30" -> settings.connected && target.peerBinding.isNotEmpty()
            "notifications15" -> settings.enabled("notifications") && local.androidrelay.companion.product.ProductPermissions.hasNotificationAccess(app)
            "shell20","debugging20","setting" -> true
            else -> false
        }
    }
    private fun connectionEffects() = obj("enabled" to settings.connectionEnabled, "pausedUntilUtcMs" to settings.pausedUntil.toString(), "offUntilUtcMs" to settings.offUntil.toString(), "debugging" to debugBundle(ConnectionDebugging.helperSnapshot(app)).values)
    companion object {
        fun overlaps(row:JSONObject,start:Long,end:Long):Boolean =
            row.isNull("firstUtcMs") || row.isNull("lastUtcMs") || (row.uint("firstUtcMs")<=end && row.uint("lastUtcMs")>=start)

        fun readEvents(events: List<JSONObject>, coverage: JSONObject, arguments: JSONObject): JSONObject {
            val from = arguments.getLong("from_minutes"); val to = arguments.getLong("to_minutes"); val end = coverage.uint("requestedEnd")
            require(to >= 0 && from >= to)
            val families = arguments.getJSONArray("families").values().toSet()
            val rows = events.filter { (families.isEmpty() || it.optString("family") in families) && overlaps(it,end-from*60000,end-to*60000) }
            var bytes=1;var count=0
            for (row in rows.asReversed()) {
                bytes+=canonical(row).toByteArray().size+1
                if (bytes>15000) break
                if (++count==256) break
            }
            return obj("ok" to true, "events" to JSONArray(rows.takeLast(count)), "coverage" to coverage, "truncated" to (count < rows.size))
        }

        internal fun doppState(state: JSONObject, receiving: Boolean, allowed: Boolean, canShow: Boolean): JSONObject =
            state.put("doppPhoneReceiving", receiving).put("phoneNotificationsAllowed", allowed).put("doppRemindersCanShow", canShow)

        internal suspend fun peerSnapshot(includePeer:Boolean,now:Long,provider:suspend () -> JSONObject?):JSONObject =
            (if (includePeer) withTimeoutOrNull(2000) {provider()} else null)
                ?: obj("available" to false,"observedAtUtcMs" to now.toString())
        fun differsFromDefault(bundle: SettingBundle): Boolean? = when (bundle.groupID) {
            "phone.contentSync" -> !same(bundle.values, contentBundle(ContentSyncPolicy()).values)
            "phone.mobileData" -> bundle.values.getBoolean("value")
            "phone.pauseNotificationsOnCellular" -> !bundle.values.getBoolean("value")
            "phone.wirelessRestoreOnBoot" -> bundle.values.getBoolean("consent")
            else -> null
        }
        fun guardSnapshot(directory: File): JSONObject = runCatching {
            val file=File(directory,"screen-guard-events.log"); val rotated=File(directory,"screen-guard-events.previous.log").isFile
            if (!file.isFile) obj("available" to false,"truncated" to rotated) else {
                val length=file.length(); val offset=maxOf(0,length-65_536)
                val bytes=RandomAccessFile(file,"r").use { f -> f.seek(offset); ByteArray(minOf(length,65_536).toInt()).also(f::readFully) }
                val lines=String(bytes).lines().let { if (offset>0) it.drop(1) else it }.filter { it.isNotEmpty() }
                obj("available" to true,"truncated" to (rotated || offset>0 || lines.size>128),"timeQuality" to "uncertain","lines" to JSONArray(lines.takeLast(128)))
            }
        }.getOrElse { obj("available" to false,"truncated" to true) }
        fun window(window: String, now: Long, zone: ZoneId = ZoneId.systemDefault()): Pair<Long, Long> =
            (when (window) { "2h" -> now-7_200_000; "today" -> Instant.ofEpochMilli(now).atZone(zone).toLocalDate().atStartOfDay(zone).toInstant().toEpochMilli(); else -> now-1_800_000 }) to now
        fun debugBundle(d: ConnectionDebugging.HelperSnapshot) = SettingBundle("phone.debugging", obj("usb" to d.usb, "wireless" to d.wireless,
            "managed" to d.managed, "managedValue" to d.managedValue, "requestedUSB" to d.requestedUSB, "requestedWireless" to d.requestedWireless, "beforeStop" to d.beforeStop))
        fun parseDebug(b: SettingBundle) = b.values.let { ConnectionDebugging.HelperSnapshot(it.getBoolean("usb"), it.getBoolean("wireless"), it.getBoolean("managed"), it.getBoolean("managedValue"), it.getBoolean("requestedUSB"), it.getBoolean("requestedWireless"), it.stringOrNull("beforeStop")) }
        fun contentBundle(p: ContentSyncPolicy) = SettingBundle("phone.contentSync", obj("automatic" to p.automaticContentSync, "cellular" to p.allowCellularContentSync, "metered" to p.allowMeteredContentSync), p.revision.toString())
        fun bootBundle(s: WirelessAdbBootSettings.HelperSnapshot) = SettingBundle("phone.wirelessRestoreOnBoot", obj("pairingID" to s.pairingID, "consent" to s.consent, "boot" to s.checkpoint.boot,
            "armed" to s.checkpoint.armed, "pending" to s.checkpoint.pending, "wifiInterrupted" to s.checkpoint.wifiInterrupted, "blockedThisBoot" to s.checkpoint.blockedThisBoot))
        fun parseBoot(b: SettingBundle) = b.values.let { WirelessAdbBootSettings.HelperSnapshot(it.getString("pairingID"), it.getBoolean("consent"), WirelessAdbBootRecovery.State(it.getInt("boot"), it.getBoolean("armed"), it.getBoolean("pending"), it.getBoolean("wifiInterrupted"), it.getBoolean("blockedThisBoot"))) }
        fun decode(raw: JSONObject, start: Long, end: Long, codes: HelperCodeTable? = null): Pair<List<JSONObject>, JSONObject> {
            val rows = raw.getJSONArray("ring"); val markers = raw.getJSONArray("ringSequence"); val anchor = raw.uint("exportUtcMs"); val mono = raw.getLong("savedAtMs")
            val events = mutableListOf<JSONObject>()
            for (i in 0 until rows.length()) {
                val row = rows.getJSONArray(i); val marker = markers.getJSONArray(i); val segment = marker.getLong(1); val code = row.getLong(1)
                val certain = segment == raw.getLong("currentSegment"); val utc = anchor - (mono - row.getLong(0))
                if (certain && utc !in start..end) continue
                val definition = codes?.lookup("phone",code)
                val event = obj("id" to "phone:$segment:${marker.getLong(0)}", "source" to "phone", "segment" to segment, "code" to code,
                    "firstUtcMs" to if (certain) maxOf(0, utc).toString() else null, "lastUtcMs" to if (certain) maxOf(0, utc).toString() else null,
                    "count" to 1, "timeQuality" to if (certain) "anchored" else "uncertain", "ageLowerMs" to maxOf(0, mono - row.getLong(0)).toString(), "family" to definition?.family, "meaning" to definition?.meaning)
                val last = events.lastOrNull()
                if (last != null && last.getLong("code") == code && last.getLong("segment") == segment && last.getString("timeQuality") == event.getString("timeQuality")) last.put("lastUtcMs", event.get("lastUtcMs")).put("count", last.getLong("count") + 1)
                else events += event
            }
            return events to obj("requestedStart" to start.toString(), "requestedEnd" to end.toString(), "oldestKnownUtcMs" to events.firstOrNull()?.opt("firstUtcMs"),
                "overwrittenCount" to raw.getLong("overwrittenCount"), "timeQuality" to if (events.all { it.getString("timeQuality") == "anchored" }) "anchored" else "uncertain", "truncated" to (raw.getLong("overwrittenCount") > 0))
        }
    }
}
