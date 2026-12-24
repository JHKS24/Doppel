package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.*
import java.io.Closeable
import java.security.SecureRandom

internal class PhoneGateway(private val permitted: () -> Boolean, private val driver: Driver,
                            private val updatePermitted: () -> Boolean = permitted,
                            private val controlDispatch: ((ByteArray, String, (V2GatewayResult) -> Boolean, (ByteArray) -> Boolean) -> Unit)? = null,
                            private val projectionPermitted: () -> Boolean = { false },
                            private val mediaSend: ((ByteArray, () -> Boolean, Boolean, ResumableVideo.Admission?, Boolean, () -> Boolean) -> Boolean)? = null,
                            private val cancelMediaWait: () -> Unit = {}) : Closeable {
    interface Resource : Closeable {
        val usesProjection: Boolean get() = false
        fun prepare(command: V2GatewayOperation)
        fun start(emit: (Int, ByteArray, Boolean) -> Boolean)
        fun control(bytes: ByteArray)
        fun controlReceipt(bytes: ByteArray) { control(bytes) }
        fun controlReceipt(bytes: ByteArray, receivedAtNs: Long): Unit = controlReceipt(bytes)
        fun controlReceipt(bytes: ByteArray, receivedAtNs: Long, expired: Boolean): Unit {
            check(!expired) { "expired" }
            return controlReceipt(bytes, receivedAtNs)
        }
        fun controlReceiptAsync(bytes: ByteArray, receivedAtNs: Long, expired: Boolean,
            completed: (Result<Unit>) -> Unit) {
            completed(runCatching { controlReceipt(bytes, receivedAtNs, expired) })
        }
        fun guard(command: V2GatewayOperation): V2GatewayResult = error("unsupported_operation")
        fun guardAsync(command: V2GatewayOperation, completed: (Result<V2GatewayResult>) -> Unit) {
            completed(runCatching { guard(command) })
        }
        fun quality(command: V2GatewayOperation): V2GatewayResult = error("unsupported_operation")
        fun qualityAsync(command: V2GatewayOperation, completed: (Result<V2GatewayResult>) -> Unit) {
            completed(runCatching { quality(command) })
        }
        fun signal(value: org.json.JSONObject, send: (org.json.JSONObject) -> Boolean) { error("unsupported_operation") }
        fun pressure(milliseconds: Long) {}
        fun requestKeyFrame() {}
        fun videoFrameTimeNs(): Long = System.nanoTime()
        fun videoFrameBytes(): Int = GatewayProtocol.MAX_MEDIA
        fun videoFreshness(): ResumableVideo.Freshness? = null
        fun routeChanged(internet: Boolean) { requestKeyFrame() }
        fun bindRealtimeControl(control: GatewayRealtimeControl) { error("unsupported_operation") }
    }
    interface Driver {
        fun create(id: String): Resource
        fun create(id: String, internetRoute: Boolean): Resource = create(id)
        fun update(command: V2GatewayOperation)
        fun requestUpdate(command: V2GatewayOperation, reply: (V2GatewayResult) -> Boolean) {
            update(command);reply(V2GatewayResult(requestID=command.requestID,ok=true,resourceID=command.resourceID))
        }
        fun createGuard(id: String): Resource = error("unsupported_operation")
        fun cleanup(command: V2GatewayOperation) { error("unsupported_operation") }
    }
    private data class Entry(val operation: V2HelperOperation, val resource: Resource,
                             var projection: Boolean = false, val terminalLane: Int = 0, val resumeVideo: Boolean = false) {
        val cancelled = java.util.concurrent.atomic.AtomicBoolean()
        val lanes = Array(3) { Any() }
        @Volatile var accepting = true
        val policyGeneration = ScreenSharingRevocation.snapshot()
    }
    private fun allowed(entry: Entry): Boolean = if (entry.projection) projectionPermitted() else permitted()
    private fun allowed(command: V2GatewayOperation): Boolean {
        if (command.operation in setOf(V2HelperOperation.COMPANIONUPDATE, V2HelperOperation.UPDATECLEANUP)) return updatePermitted()
        if (command.operation == V2HelperOperation.SCREENSTART && command.parameters["captureBackend"] == "projection") return projectionPermitted()
        if (command.operation == V2HelperOperation.AUDIOSTART && command.parameters["captureMode"] == "device")
            return permitted() || projectionPermitted()
        val entry = command.resourceID?.let { resources[it] }
        if (command.operation in setOf(V2HelperOperation.SCREENSTOP, V2HelperOperation.AUDIOSTOP) && (entry != null || command.resourceID in retired)) return true
        if (entry?.projection == true) return projectionPermitted() &&
            (command.operation == V2HelperOperation.SCREENQUALITY ||
                command.operation == V2HelperOperation.SCREENCONTROL && ScreenVideoSuspension.isVisibility(GatewayProtocol.controlBytes(command)))
        return permitted()
    }
    private val resources = mutableMapOf<String, Entry>()
    private data class Retired(val operation: V2HelperOperation, val releaseAction: String? = null,
                               val releaseReceipt: V2GatewayResult? = null, val policyGeneration: Long? = null)
    private val retired = mutableMapOf<String, Retired>()
    @Volatile private var closed = false
    @Volatile private var generation = ScreenSharingRevocation.register(this) { revokeScreenResources() }

    private fun revokeScreenResources() {
        val old = synchronized(this) {
            if (closed) return
            val old = resources.toList()
            old.forEach { (id, entry) -> retireExact(id, entry) }
            generation = ScreenSharingRevocation.register(this) { revokeScreenResources() }
            old.map { it.second }
        }
        cancelMediaWait()
        old.forEach { closeResource(it.resource) }
    }

    private fun closeResource(resource: Resource) {
        try { resource.close() } catch (error: Exception) { traceFailure("close", error) }
    }

    fun execute(bytes: ByteArray, route: String, reply: (V2GatewayResult) -> Boolean,
                emit: (ByteArray) -> Boolean,
                receivedAtNs: Long = System.nanoTime(),
                internetRoute: Boolean = false,
                inputExpired: Boolean = false) {
        val value = V2JSON.parse(bytes)
        execute(value, bytes.size, route, reply, emit, receivedAtNs, internetRoute, inputExpired)
    }
    internal fun execute(value: Map<String, Any?>, encodedSize: Int, route: String, reply: (V2GatewayResult) -> Boolean,
                emit: (ByteArray) -> Boolean,
                receivedAtNs: Long = System.nanoTime(),
                internetRoute: Boolean = false,
                inputExpired: Boolean = false) {
        val id = value["requestID"] as? String ?: error("invalid")
        var created: Pair<String, Entry>? = null
        var acknowledged = false
        val sequences = LongArray(3)
        try {
            require(encodedSize <= 4096 || value["operation"] == "screenControl") { "size" }
            val command = try { V2GatewayOperation.fromMap(value) } catch (e: Exception) {
                if (value["operation"] !in V2HelperOperation.entries.map { it.wire }) error("unsupported_operation")
                throw e
            }
            GatewayProtocol.validate(command)
            PhoneScreenCapabilities.requireCapture(command)
            require(!inputExpired || command.operation == V2HelperOperation.SCREENCONTROL) { "invalid" }
            synchronized(this) {
                check(!closed && allowed(command) && ScreenSharingRevocation.current(generation)) { "permission" }
            }
            val resourceID = command.resourceID
            when (command.operation) {
                V2HelperOperation.SCREENSTART, V2HelperOperation.AUDIOSTART -> {
                    val resource = synchronized(this) {
                        val minted = ByteArray(16).also(random::nextBytes).joinToString("") { "%02x".format(it) }
                        check(minted !in retired && minted !in resources) { "replay" }
                        val entry = Entry(command.operation, driver.create(minted, internetRoute),
                            resumeVideo = command.parameters["media"] == ResumableVideo.FORMAT,
                            projection = command.parameters["captureBackend"] == "projection",
                            terminalLane = if (command.parameters["media"] == "google-video-v1") 2 else if (command.operation == V2HelperOperation.AUDIOSTART) 1 else 0)
                        resources[minted] = entry
                        (minted to entry).also { created = it }
                    }
                    val freshness = if (command.parameters["media"] == ResumableVideo.FORMAT)
                        resource.second.resource.videoFreshness() ?: ResumableVideo.Freshness({ if (it()) resource.second.resource.requestKeyFrame() },
                            created = resource.second.resource::videoFrameTimeNs, size = resource.second.resource::videoFrameBytes,
                            pressure = resource.second.resource::pressure) else null
                    val mediaEncoder = GatewayProtocol.MediaEncoder(resource.first)
                    val mediaEmit: (Int, ByteArray, Boolean) -> Boolean = { lane, data, end ->
                        synchronized(resource.second.lanes[lane]) {
                            val terminal = end && lane == resource.second.terminalLane
                            val media = synchronized(this) {
                                if (closed || !ScreenSharingRevocation.current(generation) || resources[resource.first] !== resource.second ||
                                    (!end && !allowed(resource.second))) null
                                else {
                                    val frame = mediaEncoder.encode(lane, sequences[lane], end, data)
                                    frame
                                }
                            }
                            val video = if (lane == 0 && !end) freshness?.fragment(data) else null
                            try {
                                if (media == null) false else {
                                    val sent = video?.live() != false && (mediaSend?.invoke(media,
                                        { !resource.second.cancelled.get() && !closed && ScreenSharingRevocation.current(resource.second.policyGeneration) }, !terminal, video,
                                        end && lane == 0 && freshness != null, { resource.second.accepting }) ?: emit(media))
                                    if (sent || video != null) sequences[lane]++
                                    if (!sent) video?.drop()
                                    sent || video != null
                                }
                            }
                            finally {
                                if (terminal && media != null && retireExact(resource.first, resource.second, cancelPending = false)) {
                                    cancelMediaWait()
                                    resource.second.resource.close()
                                }
                            }
                        }
                    }
                    if (command.parameters["control"] == GatewayRealtimeControl.FORMAT) {
                        val key = resource.first
                        val entry = resource.second
                        val control = GatewayRealtimeControl(key,
                            live = { synchronized(this) {
                                !closed && permitted() && ScreenSharingRevocation.current(generation) && resources[key] === entry
                            } },
                            execute = { data, receipt ->
                                val reply: (V2GatewayResult) -> Boolean = { receipt(V2JSON.encode(it)) }
                                val dispatch = controlDispatch
                                if (dispatch != null) dispatch(data, route, reply, emit)
                                else execute(data, route, reply, emit)
                            },
                            onFailure = { mediaEmit(entry.terminalLane, ByteArray(0), true) })
                        entry.resource.bindRealtimeControl(control)
                    }
                    resource.second.resource.prepare(command)
                    synchronized(this) {
                        if (command.operation == V2HelperOperation.AUDIOSTART)
                            resource.second.projection = resource.second.resource.usesProjection
                        check(!closed && allowed(resource.second) && ScreenSharingRevocation.current(generation) && resources[resource.first] === resource.second) { "permission" }
                        check(reply(V2GatewayResult(requestID = id, ok = true, resourceID = resource.first))) { "unavailable" }
                        acknowledged = true
                    }
                    resource.second.resource.start(mediaEmit)
                }
                V2HelperOperation.SCREENCONTROL -> {
                    val entry = owned(checkNotNull(resourceID), route, V2HelperOperation.SCREENSTART)
                    check(!entry.projection || ScreenVideoSuspension.isVisibility(GatewayProtocol.controlBytes(command))) { "permission" }
                    entry.resource.controlReceiptAsync(GatewayProtocol.controlBytes(command), receivedAtNs, inputExpired) { result ->
                        val response = runCatching {
                            result.getOrThrow()
                            check(owned(checkNotNull(resourceID), route, V2HelperOperation.SCREENSTART) === entry) { "expired" }
                            check(!inputExpired) { "expired" }
                            V2GatewayResult(requestID = id, ok = true, resourceID = resourceID)
                        }.getOrElse { error -> V2GatewayResult(requestID = id, ok = false,
                            code = GatewayProtocol.errorCode(error as? Exception ?: IllegalStateException(error))) }
                        reply(response)
                    }
                }
                V2HelperOperation.SCREENSTOP, V2HelperOperation.AUDIOSTOP -> {
                    val start = if (command.operation == V2HelperOperation.SCREENSTOP) V2HelperOperation.SCREENSTART else V2HelperOperation.AUDIOSTART
                    val key = checkNotNull(resourceID)
                    val entry = synchronized(this) {
                        val old = retired[key]
                        if (old != null) {
                            check(old.operation == start) { "permission" }
                            null
                        } else owned(key, route, start, requireAuthority = false)
                    }
                    entry?.let {
                        it.cancelled.set(true)
                        cancelMediaWait()
                        synchronized(it) {
                            if (retireExact(key, it)) it.resource.close()
                        }
                    }
                    reply(V2GatewayResult(requestID = id, ok = true, resourceID = resourceID))
                }
                V2HelperOperation.COMPANIONUPDATE -> {
                    driver.requestUpdate(command) { result ->
                        val live=synchronized(this) { !closed && updatePermitted() && ScreenSharingRevocation.current(generation) }
                        live && reply(result)
                    }
                }
                V2HelperOperation.GUARDACQUIRE, V2HelperOperation.GUARDRENEW, V2HelperOperation.GUARDRELEASE -> {
                    if (command.operation == V2HelperOperation.GUARDRELEASE) {
                        val confirmed = synchronized(this) {
                            retired[resourceID]?.takeIf { old ->
                                old.releaseAction == command.parameters["action"] &&
                                    old.policyGeneration?.let(ScreenSharingRevocation::current) == true
                            }?.releaseReceipt
                        }
                        if (confirmed != null) { reply(confirmed.copy(requestID = id)); return }
                    }
                    val replaced = mutableListOf<Resource>()
                    val key = try { resourceID ?: synchronized(this) {
                        check(command.operation == V2HelperOperation.GUARDACQUIRE) { "invalid" }
                        resources.filterValues { it.operation == V2HelperOperation.GUARDACQUIRE }.toList().forEach { (id, old) ->
                            retireExact(id, old); replaced.add(old.resource)
                        }
                        val minted = ByteArray(16).also(random::nextBytes).joinToString("") { "%02x".format(it) }
                        check(minted !in retired && minted !in resources) { "replay" }
                        val entry = Entry(V2HelperOperation.GUARDACQUIRE, driver.createGuard(minted))
                        resources[minted] = entry; created = minted to entry; minted
                    } } finally { replaced.forEach(::closeResource) }
                    val entry = owned(key, route, V2HelperOperation.GUARDACQUIRE)
                    entry.resource.guardAsync(command) { result ->
                        try {
                            val response = runCatching {
                                val response = result.getOrThrow().copy(resourceID = key)
                                synchronized(this) { check(!closed && permitted() && resources[key] === entry) { "permission" } }
                                response
                            }.getOrElse { error ->
                                traceFailure("guard", error)
                                if (created != null) {
                                    synchronized(this) { retireExact(key, entry) }; entry.resource.close()
                                }
                                V2GatewayResult(requestID = id, ok = false,
                                    guardReason = local.androidrelay.companion.guard.GuardProvider.reason(error),
                                    code = if (error is local.androidrelay.companion.adb.ShellBootstrapBusy) V2ErrorCode.SHELL_BOOTSTRAP_REQUIRED
                                        else GatewayProtocol.errorCode(error as? Exception ?: IllegalStateException(error)))
                            }
                            if (command.operation == V2HelperOperation.GUARDRELEASE && response.ok && response.guardPhase == V2GuardPhase.RELEASED) {
                                synchronized(this) {
                                    if (retireExact(key, entry)) retired[key] = Retired(entry.operation,
                                        command.parameters["action"] as String, response, entry.policyGeneration)
                                }
                            }
                            reply(response)
                        } finally {
                            if (command.operation == V2HelperOperation.GUARDRELEASE) {
                                retireExact(key, entry); entry.resource.close()
                            }
                        }
                    }
                }
                V2HelperOperation.SCREENQUALITY -> {
                    val entry = owned(checkNotNull(resourceID), route, V2HelperOperation.SCREENSTART)
                    entry.resource.qualityAsync(command) { result ->
                        reply(result.getOrElse { error -> V2GatewayResult(requestID = id, ok = false,
                            code = GatewayProtocol.errorCode(error as? Exception ?: IllegalStateException(error))) })
                    }
                }
                V2HelperOperation.UPDATECLEANUP -> {
                    driver.cleanup(command)
                    reply(V2GatewayResult(requestID = id, ok = true, resourceID = resourceID))
                }
                V2HelperOperation.PROVISION -> error("unsupported_operation")
            }
        } catch (error: Exception) {
            traceFailure("execute", error)
            created?.let { (key, entry) ->
                val removed = synchronized(this) { retireExact(key, entry) }
                cancelMediaWait()
                if (removed) synchronized(entry.lanes[entry.terminalLane]) {
                    closeResource(entry.resource)
                    if (acknowledged) {
                        val lane = entry.terminalLane
                        val end = GatewayProtocol.Media(key, lane, sequences[lane], true, ByteArray(0)).encode()
                        if (mediaSend?.invoke(end, { true }, false, null, lane == 0 && entry.resumeVideo, { true }) ?: emit(end)) sequences[lane]++
                    }
                }
            }
            if (!acknowledged) reply(V2GatewayResult(requestID = id, ok = false,
                code = if (error is local.androidrelay.companion.adb.ShellBootstrapBusy) V2ErrorCode.SHELL_BOOTSTRAP_REQUIRED
                    else GatewayProtocol.errorCode(error)))
        }
    }
    private fun traceFailure(operation: String, error: Throwable) {
        runCatching {
            val root = generateSequence(error) { it.cause?.takeIf { cause -> cause !== it } }.take(8).last()
            val frames = root.stackTrace.take(6).joinToString(" <- ") { "${it.className}.${it.methodName}:${it.lineNumber}" }
            android.util.Log.w("RelayGatewayFailure", "$operation type=${root.javaClass.simpleName} code=${GatewayProtocol.errorCode(root as? Exception ?: IllegalStateException())} site=$frames")
        }
    }
    @Synchronized private fun retireExact(id: String, entry: Entry, cancelPending: Boolean = true): Boolean {
        if (resources[id] !== entry) return false
        entry.accepting = false
        if (cancelPending) entry.cancelled.set(true)
        resources.remove(id); retired[id] = Retired(entry.operation)
        return true
    }
    @Synchronized private fun owned(id: String, route: String, operation: V2HelperOperation, requireAuthority: Boolean = true): Entry {
        check(!closed && ScreenSharingRevocation.current(generation)) { "permission" }
        val entry = resources[id] ?: error("not_found")
        check(entry.operation == operation && (!requireAuthority || allowed(entry))) { "permission" }
        return entry
    }
    fun retire(route: String) = Unit
    fun routeChanged(internet: Boolean = false) {
        val screens = synchronized(this) { resources.values.filter { it.operation == V2HelperOperation.SCREENSTART } }
        screens.forEach { runCatching { it.resource.routeChanged(internet) } }
    }
    fun pressure(id: String, route: String, milliseconds: Long) {
        val entry = synchronized(this) { resources[id]?.takeIf { !closed && allowed(it) && ScreenSharingRevocation.current(generation) } } ?: return
        entry.resource.pressure(milliseconds)
    }
    fun signal(bytes: ByteArray, route: String, send: (ByteArray) -> Boolean) {
        val envelope = RealtimeScreenV2Adapter.envelope(bytes)
        val value = RelayEnvelopeCodec.payload(envelope)
        val id = value.getString("resourceID")
        val late = synchronized(this) {
            check(!closed && ScreenSharingRevocation.current(generation)) { "permission" }
            retired.containsKey(id) || resources[id]?.cancelled?.get() == true
        }
        if (late) return
        val entry = owned(id, route, V2HelperOperation.SCREENSTART)
        synchronized(entry) {
            val live = synchronized(this) {
                !entry.cancelled.get() && !closed && allowed(entry) && ScreenSharingRevocation.current(generation) && resources[id] === entry
            }
            if (!live) return
            entry.resource.signal(value) { response ->
                val current = synchronized(this) {
                    !closed && allowed(entry) && ScreenSharingRevocation.current(generation) && resources[id] === entry
                }
                if (!current) false else {
                    val reply = RelayEnvelopeCodec.create(local.androidrelay.companion.protocol.RelayMessageKind.SCREEN_SIGNAL,
                        response.put("resourceID", id))
                    send(RelayEnvelopeCodec.encode(reply))
                }
            }
        }
    }

    override fun close() {
        val old = synchronized(this) { if (closed) return; closed = true; resources.values.toList().also { resources.clear(); retired.clear() } }
        old.forEach { it.cancelled.set(true) }
        cancelMediaWait()
        ScreenSharingRevocation.remove(this)
        old.forEach { closeResource(it.resource) }
    }
    companion object { private val random = SecureRandom() }
}
