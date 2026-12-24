package local.androidrelay.companion.relay

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Surface
import local.androidrelay.companion.protocolv2.V2GatewayResult
import local.androidrelay.companion.protocolv2.V2JSON
import local.androidrelay.companion.protocolv2.V2OpenedRecord
import local.androidrelay.companion.protocolv2.V2RecordKind
import org.json.JSONObject
import java.util.UUID

internal interface ReverseScreenDispatch {
    fun post(action: Runnable)
    fun postDelayed(action: Runnable, delayMillis: Long)
}
private class ReverseScreenMainDispatch : ReverseScreenDispatch {
    private val handler = Handler(Looper.getMainLooper())
    override fun post(action: Runnable) { handler.post(action) }
    override fun postDelayed(action: Runnable, delayMillis: Long) { handler.postDelayed(action, delayMillis) }
}

internal class ReverseScreenClient(private val main: ReverseScreenDispatch = ReverseScreenMainDispatch()) {
    private val CAPABILITY = "reverseScreenV1"
    private val lock = Any()
    private class Route(val session: RelayPhoneSession, val path: String, val priority: Int,
        val live: () -> Boolean, val send: (ByteArray) -> Boolean)
    private class Viewer(val id: String, val route: Route, val surface: Surface, val viewOnly: Boolean, val status: (String) -> Unit,
        val geometry: (Int, Int) -> Unit, val presented: (Long) -> Unit) { var resource: String? = null; var receiver: IndependentSurfaceReceiver? = null; var presentedGeneration = 0L; var presentationEpoch = 0L; val recovery = ReverseScreenRecoveryProgress() }
    private class Pending(val route: Route, val operation: String, var viewer: Viewer?, val resource: String?, var completion: ((ReverseScreenInputDisposition) -> Unit)?)
    private class Provisional(val route: Route, val inbox: ReverseScreenMediaInbox, val at: Long)
    private val routes = mutableListOf<Route>()
    private val pending = mutableMapOf<String, Pending>()
    private val media = mutableMapOf<String, Provisional>()
    private val retired = mutableMapOf<String, Route>()
    private var current: Viewer? = null
    private val surfaceRelease = SurfaceReleaseBarrier<Surface>()
    private val returnWatchers = linkedSetOf<() -> Unit>()
    private var lastPairing: String? = null
    fun watchMacReturn(watcher: () -> Unit): () -> Unit = synchronized(lock) {
        returnWatchers.add(watcher)
        return { synchronized(lock) { returnWatchers.remove(watcher); Unit } }
    }
    private fun offerReturn(pairing: String) {
        if (lastPairing != null && lastPairing != pairing) return
        if (routes.none { it.session.pairingID == pairing && it.live() && it.session.applicationReady && RelayPhoneSessions.isPrimary(it.session) }) return
        val watchers = returnWatchers.toList()
        if (watchers.isNotEmpty()) main.post { watchers.forEach { it() } }
    }
    fun register(session: RelayPhoneSession, path: String, priority: Int, live: () -> Boolean, send: (ByteArray) -> Boolean): Unit = synchronized(lock) {
        if (!session.applicationReady || !session.channel.negotiatedCapabilities.containsAll(listOf(CAPABILITY, "helperGatewayV2", IndependentH264.CAPABILITY))) return
        if (routes.any { it.session === session && it.path == path }) return
        routes.add(Route(session, path, priority, live, send))
        offerReturn(session.pairingID)
    }
    fun routeClosed(session: RelayPhoneSession, path: String) = synchronized(lock) {
        val removed = routes.filter { it.session === session && (it.path == path || it.path.startsWith("$path/")) }
        routes.removeAll(removed.toSet())
        val lost = current?.takeIf { it.route in removed }
        lost?.let { notify(it, "Mac 연결이 종료됐어요"); retireViewer(it, sendStop = false) }
        pending.entries.removeAll { it.value.route in removed }
        media.entries.removeAll { entry -> if (entry.value.route in removed) { entry.value.inbox.discard(); true } else false }
        retired.entries.removeAll { it.value in removed }
        lost?.let { offerReturn(it.route.session.pairingID) }
    }
    fun sessionClosed(session: RelayPhoneSession) = synchronized(lock) {
        routes.filter { it.session === session }.map { it.path }.forEach { routeClosed(session, it) }
    }
    fun authorityChanged() = synchronized(lock) {
        current?.takeIf { !RelayPhoneSessions.isPrimary(it.route.session) }?.let {
            notify(it, ReverseScreenStatus.ROUTE_CHANGED); retireViewer(it, sendStop = true)
        }
        if (current == null) lastPairing?.let(::offerReturn)
    }
    fun start(id: String, surface: Surface, viewOnly: Boolean = true, status: (String) -> Unit, geometry: (Int, Int) -> Unit,
        presented: (Long) -> Unit = {}) = synchronized(lock) {
        current?.let { retireViewer(it, sendStop = true) }
        val route = ReverseScreenRouteSelection.select(routes, { it.live() && it.session.applicationReady }, { RelayPhoneSessions.isPrimary(it.session) })
        if (route == null || !surface.isValid || !IndependentVideoNative.available) { main.post { status("Mac 연결 또는 앱 업데이트가 필요해요") }; return }
        if (!viewOnly && "reverseScreenInputV1" !in route.session.channel.negotiatedCapabilities) { main.post { status("Mac 앱 업데이트가 필요해요") }; return }
        val viewer = Viewer(id, route, surface, viewOnly, status, geometry, presented); current = viewer
        lastPairing = route.session.pairingID
        surfaceRelease.after(surface) { synchronized(lock) {
            if (current === viewer && surface.isValid) request(route, "macScreenStart", null, JSONObject().put("viewerID", id).put("maxSize", 1920)
                .put("maxFps", 30).put("bitRate", 8_000_000).put("viewOnly", viewOnly), viewer)
        } }
        notify(viewer, ReverseScreenStatus.CONNECTING)
    }
    fun stop(id: String) = synchronized(lock) { current?.takeIf { it.id == id }?.let { retireViewer(it, sendStop = true) } }
    fun supportsText(viewerID: String): Boolean = synchronized(lock) {
        current?.let { it.id == viewerID && !it.viewOnly && it.resource != null && it.route.live() && it.surface.isValid &&
            it.route.session.applicationReady && RelayPhoneSessions.isPrimary(it.route.session) && it.route.session.channel.negotiatedCapabilities.containsAll(listOf("reverseScreenInputV1", ReverseScreenText.CAPABILITY)) } == true
    }
    fun sendInput(viewerID: String, draft: ReverseScreenInputDraft, sequence: Long, completion: (ReverseScreenInputDisposition) -> Unit): Boolean = synchronized(lock) {
        val viewer = current?.takeIf { it.id == viewerID && !it.viewOnly && it.resource != null && it.route.live() && it.surface.isValid &&
            it.route.session.applicationReady && RelayPhoneSessions.isPrimary(it.route.session) && "reverseScreenInputV1" in it.route.session.channel.negotiatedCapabilities } ?: return false
        val textAdmission = ReverseScreenText.admit(draft, supportsText(viewerID))
        val admission = ReverseScreenPresentationInputAdmission.admit(textAdmission.wire, viewer.presentedGeneration)
        val wire = admission.wire
        val fields = JSONObject(wire.fields).put("action", wire.action).put("generation", wire.generation).put("sequence", sequence)
        request(viewer.route, "macScreenInput", viewer.resource, fields, null) { disposition ->
            completion(if (disposition == ReverseScreenInputDisposition.CLOSED) disposition else if (textAdmission.rejected) ReverseScreenInputDisposition.REJECTED
                else if (admission.stale) ReverseScreenInputDisposition.STALE else disposition)
        }
    }
    private fun retireViewer(viewer: Viewer, sendStop: Boolean) {
        if (current === viewer) current = null
        viewer.receiver?.let { receiver ->
            surfaceRelease.begin(viewer.surface)
            receiver.close { surfaceRelease.released(viewer.surface) }
        }; viewer.receiver = null
        viewer.resource?.let { id ->
            media.remove(id)?.inbox?.discard(); retired[id] = viewer.route
            if (sendStop) request(viewer.route, "macScreenStop", id, JSONObject(), null)
        }
        pending.values.filter { it.viewer === viewer }.forEach { it.viewer = null }
        pending.values.filter { it.route === viewer.route && it.resource == viewer.resource && it.completion != null }.forEach {
            val callback = it.completion; it.completion = null; main.post { callback?.invoke(ReverseScreenInputDisposition.CLOSED) }
        }
    }
    private fun request(route: Route, operation: String, resource: String?, parameters: JSONObject, viewer: Viewer?, completion: ((ReverseScreenInputDisposition) -> Unit)? = null): Boolean {
        val recovery = if (operation == "macScreenQuality") current?.takeIf { it.route === route && it.resource == resource }?.recovery else null
        if (recovery?.waiting == true) return true
        if (pending.size >= 65536 || retired.size >= 65536 || !route.live() || operation != "macScreenStop" && !RelayPhoneSessions.isPrimary(route.session)) {
            main.post { completion?.invoke(ReverseScreenInputDisposition.CLOSED) }; viewer?.let { notify(it, "Mac 연결을 다시 열어 주세요"); retireViewer(it, false) }; return false
        }
        val id = UUID.randomUUID().toString()
        val objectValue = JSONObject().put("type", "gatewayOperation").put("requestID", id).put("operation", operation).put("parameters", parameters)
        if (resource != null) objectValue.put("resourceID", resource)
        val checkpoint = recovery?.requested() ?: 0
        pending[id] = Pending(route, operation, viewer, resource, completion)
        if (!route.send(objectValue.toString().toByteArray(Charsets.UTF_8))) {
            pending.remove(id); main.post { completion?.invoke(ReverseScreenInputDisposition.CLOSED) }
            val affected = viewer ?: current?.takeIf { it.route === route && it.resource == resource && operation in listOf("macScreenInput", "macScreenQuality") }
            affected?.let { notify(it, "Mac 연결이 종료됐어요"); retireViewer(it, true) }; return false
        }
        if (viewer != null) main.postDelayed({ synchronized(lock) {
            if (pending[id]?.viewer === viewer && current === viewer) { notify(viewer, ReverseScreenStatus.APPROVAL_UNANSWERED); retireViewer(viewer, true) }
        } }, 10_000)
        else if (operation == "macScreenQuality") main.postDelayed({ synchronized(lock) {
            if (recovery != null && !recovery.recovered(checkpoint)) current?.takeIf { it.route === route && it.resource == resource && it.recovery === recovery }?.let {
                notify(it, "화면을 복구하지 못했어요. 다시 연결해 주세요."); retireViewer(it, true)
            }
        } }, 5000)
        else if (operation == "macScreenInput") main.postDelayed({ synchronized(lock) {
            val owner = pending[id]
            if (owner?.completion != null) {
                val callback = owner.completion; owner.completion = null; main.post { callback?.invoke(ReverseScreenInputDisposition.BUSY) }
            }
        } }, 2000)
        return true
    }
    fun receive(session: RelayPhoneSession, path: String, record: V2OpenedRecord): Boolean = synchronized(lock) {
        if (record.kind !in listOf(V2RecordKind.SCREEN_CONTROL, V2RecordKind.SCREEN_DATA)) return false
        if (record.kind == V2RecordKind.SCREEN_CONTROL) {
            val value = V2JSON.parse(record.plaintext)
            if (value["type"] != "gatewayResult") return false
            require(CAPABILITY in session.channel.negotiatedCapabilities) { "capability_required" }
            val result = V2GatewayResult.fromMap(value)
            val owner = pending[result.requestID] ?: error("invalid")
            require(owner.route.session === session && owner.route.path == path) { "permission" }
            if (owner.operation == "macScreenInput" && result.resourceID != null) require(result.resourceID == owner.resource) { "permission" }
            if (owner.operation != "macScreenStart" && result.ok) require(result.resourceID == owner.resource) { "permission" }
            val disposition = if (owner.operation == "macScreenInput") {
                when (value["inputDisposition"]) {
                    "applied" -> { require(result.ok); ReverseScreenInputDisposition.APPLIED }
                    "stale" -> { require(result.ok); ReverseScreenInputDisposition.STALE }
                    "busy" -> { require(!result.ok); ReverseScreenInputDisposition.BUSY }
                    "closed" -> { require(!result.ok); ReverseScreenInputDisposition.CLOSED }
                    "rejected" -> { require(!result.ok); ReverseScreenInputDisposition.REJECTED }
                    else -> ReverseScreenInputDisposition.CLOSED
                }
            } else if (result.ok) ReverseScreenInputDisposition.APPLIED else ReverseScreenInputDisposition.CLOSED
            pending.remove(result.requestID)
            val callback = owner.completion; owner.completion = null
            main.post { callback?.invoke(disposition) }
            if (owner.operation == "macScreenStart") {
                val viewer = owner.viewer
                if (!result.ok) { if (current === viewer && viewer != null) { notify(viewer, ReverseScreenStatus.startRefused(result.code)); retireViewer(viewer, false) }; discardUnclaimed(owner.route); return true }
                val id = checkNotNull(result.resourceID)
                val provisional = media[id]
                require(provisional == null || provisional.route === owner.route) { "permission" }
                if (viewer == null || current !== viewer || retired[id] === owner.route || !viewer.surface.isValid || !owner.route.live() || !RelayPhoneSessions.isPrimary(owner.route.session) ||
                    provisional != null && SystemClock.elapsedRealtime() - provisional.at >= 5000) {
                    if (viewer != null && current === viewer) { notify(viewer, "화면 연결이 지연돼 다시 연결이 필요해요"); retireViewer(viewer, false) }
                    media.remove(id)?.inbox?.discard(); retired[id] = owner.route
                    request(owner.route, "macScreenStop", id, JSONObject(), null); return true
                }
                viewer.resource = id
                val inbox = provisional?.inbox ?: ReverseScreenMediaInbox(id).also { media[id] = Provisional(owner.route, it, SystemClock.elapsedRealtime()) }
                val receiver = IndependentSurfaceReceiver(id, viewer.surface, recover = {
                    synchronized(lock) { if (current === viewer && viewer.resource == id) request(owner.route, "macScreenQuality", id, JSONObject().put("requestKeyFrame", true), null) }
                }, failed = { synchronized(lock) { if (current === viewer) { notify(viewer, "화면 연결이 종료됐어요"); retireViewer(viewer, true) } } }, geometry = { config ->
                    main.post { synchronized(lock) { if (current === viewer && viewer.resource == id) { viewer.geometry(config.width, config.height); viewer.status(if (viewer.viewOnly) ReverseScreenStatus.LIVE_VIEW else ReverseScreenStatus.LIVE_CONTROL) } } }
                }, presented = { config ->
                    val epoch = synchronized(lock) { viewer.presentationEpoch }
                    main.post { synchronized(lock) { if (current === viewer && viewer.resource == id && epoch == viewer.presentationEpoch) { viewer.recovery.presented(); viewer.presentedGeneration = config.generation.toLong(); viewer.presented(config.generation.toLong()) } } }
                }, presentationInvalidated = {
                    val epoch = synchronized(lock) { viewer.presentedGeneration = 0; ++viewer.presentationEpoch }
                    main.post { synchronized(lock) { if (current === viewer && viewer.resource == id && epoch == viewer.presentationEpoch) viewer.presented(0) } }
                })
                viewer.receiver = receiver
                if (!inbox.bind(receiver::offer, receiver::close)) { notify(viewer, "화면 연결이 종료됐어요"); retireViewer(viewer, true) }
                discardUnclaimed(owner.route)
            }
            return true
        }
        require(CAPABILITY in session.channel.negotiatedCapabilities && session.applicationReady) { "capability_required" }
        val value = GatewayProtocol.media(record.plaintext)
        require(value.lane == 0) { "invalid" }
        val resource = value.resource
        retired[resource]?.let { require(it.session === session && it.path == path) { "permission" }; return true }
        var slot = media[resource]
        if (slot == null) {
            val route = routes.singleOrNull { it.session === session && it.path == path } ?: error("permission")
            val starts = pending.values.count { it.route === route && it.operation == "macScreenStart" }
            require(starts > media.values.count { it.route === route && current?.resource != it.inbox.resource }) { "permission" }
            require(media.size < 128) { "size" }
            slot = Provisional(route, ReverseScreenMediaInbox(resource), SystemClock.elapsedRealtime()); media[resource] = slot
        }
        require(slot.route.session === session && slot.route.path == path) { "permission" }
        authorityChanged()
        val active = current?.takeIf { it.route === slot.route }
        val retain = active?.resource == null && active != null && SystemClock.elapsedRealtime() - slot.at < 5000
        val previousGap = slot.inbox.gapSequence
        if (!slot.inbox.receive(value, retain, 8 * 1024 * 1024 - media.values.sumOf { it.inbox.bufferedBytes })) {
            failMedia(resource, slot)
        }
        val gap = slot.inbox.gapSequence
        if (gap != null && gap != previousGap) main.postDelayed({ synchronized(lock) {
            if (media[resource] === slot && slot.inbox.gapSequence == gap) failMedia(resource, slot)
        } }, 5000)
        if (slot.inbox.hasEnded && active?.resource == resource) { notify(active, ReverseScreenStatus.SHARING_ENDED); retireViewer(active, false) }
        return true
    }
    private fun failMedia(resource: String, slot: Provisional) {
        val viewer = current?.takeIf { it.route === slot.route && it.resource == resource }
        if (viewer != null) { notify(viewer, "화면이 많이 늦어져서 다시 연결해야 해요"); retireViewer(viewer, true) }
        media.remove(resource)?.inbox?.discard(); retired[resource] = slot.route
        if (viewer == null) request(slot.route, "macScreenStop", resource, JSONObject(), null)
    }
    private fun discardUnclaimed(route: Route) {
        val viewer = current
        if (viewer != null && pending.values.any { it.route === route && it.operation == "macScreenStart" && it.viewer === viewer }) return
        val unclaimed = media.values.filter { it.route === route && it.inbox.resource != current?.resource }
        unclaimed.forEach { it.inbox.discard() }
        if (pending.values.none { it.route === route && it.operation == "macScreenStart" }) {
            unclaimed.forEach { media.remove(it.inbox.resource); retired[it.inbox.resource] = route }
        }
    }
    private fun notify(viewer: Viewer, text: String) { main.post { synchronized(lock) { if (current === viewer || current == null) viewer.status(text) } } }
}
