package local.androidrelay.companion.relay

import android.content.Context
import java.net.Socket
import java.net.InetSocketAddress
import local.androidrelay.companion.adb.RetainedShellBrokerOwner
import local.androidrelay.companion.adb.RetainedShellProtocol
import local.androidrelay.companion.protocolv2.*
import java.io.Closeable
import java.nio.ByteBuffer
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit

internal class PhoneGatewayResources(private val context: Context, private val pairingID: String,
    private val admitted: () -> Boolean = { false }, private val shellApproved: () -> Boolean = { false }) : PhoneGateway.Driver {
    override fun create(id: String): PhoneGateway.Resource = create(id, internetRoute = false)
    override fun create(id: String, internetRoute: Boolean): PhoneGateway.Resource =
        Capture(context, admitted, resourceID = id, internetRoute = internetRoute, shellApproved = shellApproved, pairingID = pairingID)
    override fun createGuard(id: String): PhoneGateway.Resource = GatewayGuard(context, admitted, shellApproved)
    override fun cleanup(command: V2GatewayOperation) = GatewayUpdates.cleanup(context, pairingID, command)
    override fun update(command: V2GatewayOperation) { error("unsupported_operation") }
    override fun requestUpdate(command: V2GatewayOperation, reply: (V2GatewayResult) -> Boolean) {
        GatewayUpdates.install(context,pairingID,command,admitted,reply)
    }
    internal class Capture(private val context: Context, private val admitted: () -> Boolean,
        private val closed: GatewayCaptureLifetime = GatewayCaptureLifetime(RelayFailureDiagnostics::capture),
        private val sockets: MutableMap<Int, Socket> = mutableMapOf(), private val resourceID: String = "",
        private val internetRoute: Boolean = false, private val shellApproved: () -> Boolean = { false },
        private val pairingID: String? = null,
        private var pauseVideo: ((Boolean) -> Unit)? = null) : PhoneGateway.Resource {
        private val owned = CopyOnWriteArrayList<Closeable>(sockets.values)
        private var firstLane = 0
        private var terminalLane = 0
        private var preamble = ByteArray(0)
        private var resumeVideo = false
        private var videoFrameStartedNs = 0L
        private var videoFrameReadNs = 0L
        private var videoFrameBytes = 0
        override fun videoFrameTimeNs() = videoFrameStartedNs
        override fun videoFrameBytes() = videoFrameBytes
        private var control: Socket? = null
        private var touchCoordinates: GatewayTouchCoordinates? = null
        @Volatile private var captureGeometry: GatewayTouchCoordinates.Geometry? = null
        private fun captureGeometryChanged(value: IntArray) {
            check(value.size >= 3 && value[0] >= 2 && value[1] >= 2 && value[2] in 0..3) { "geometry" }
            captureGeometry = GatewayTouchCoordinates.Geometry(value[0], value[1], value[2])
        }
        private var encoderControl: GatewayEncoderControl? = null
        private var qualitySocket: Socket? = null
        private var connectQuality: (() -> Socket)? = null
        private var ceiling = 0
        private var sizeCeiling = 0
        private var encoderBitrate = 0
        private val routeBitrate = GatewayRouteBitrate(internetRoute)
        private val localOnly: Boolean get() = pairingID?.let {
            RelayConfigurationStore.loadPairing(context, it)?.localOnly
        } == true
        private var realtime: GatewayRealtimeScreen? = null
        @Volatile override var usesProjection = false
            private set
        private var realtimeSender: RelayGoogleScreenSender? = null
        private var projectionAudio: ProjectionAudioCapture? = null
        private val inputRequests = RelayTargetQueues(RelayExecution.gatewayReaders, 64)
        private val qualityRequests = RelayTargetQueues(RelayExecution.gatewayReaders)
        private var realtimeControl: GatewayRealtimeControl? = null
        private val endEmission = java.util.concurrent.atomic.AtomicReference<((Int, ByteArray, Boolean) -> Boolean)?>(null)
        override fun bindRealtimeControl(control: GatewayRealtimeControl) {
            check(!closed.get() && realtimeControl == null) { "invalid" }
            realtimeControl = control
        }
        @Volatile private var signalSend: ((org.json.JSONObject) -> Boolean)? = null
        private val pressure = GatewayPressureReceipt()
        override fun pressure(milliseconds: Long) { pressure.record(milliseconds) }
        private val freshness = ResumableVideo.Freshness(::queueSync, created = ::videoFrameTimeNs,
            size = { videoFrameBytes }, pressure = { pressure(it) }, read = { videoFrameReadNs })
        override fun videoFreshness() = freshness
        private fun <T : Closeable> own(value: T): T {
            owned.add(value)
            if (closed.get()) { value.close(); owned.remove(value); error("cancelled") }
            return value
        }
        override fun prepare(command: V2GatewayOperation) {
            var stage = 1
            try {
                PhoneScreenCapabilities.requireCapture(command)
                val audioOnly = command.operation == V2HelperOperation.AUDIOSTART
                resumeVideo = command.parameters["media"] == ResumableVideo.FORMAT
                val realtimeVideo = !audioOnly && command.parameters["media"] == RelayGoogleScreenSender.FORMAT
                val separateVideo = realtimeVideo
                terminalLane = if (realtimeVideo) 2 else if (audioOnly) 1 else 0
                if (audioOnly && (!shellApproved() || !RetainedShellBrokerOwner.alive(context)) && CompositedCaptureProvider.ready) {
                    check(command.parameters["captureMode"] == "device") { "unsupported_operation" }
                    usesProjection = true
                    val capture = own(ProjectionAudioCapture(CompositedCaptureProvider.audioProjection()) { close() })
                    capture.prepare((command.parameters["channels"] as Number).toInt())
                    projectionAudio = capture
                    firstLane = 1
                    preamble = ByteBuffer.allocate(69).apply { position(65); putInt(0x00616163) }.array()
                    return
                }
                if (realtimeVideo) {
                    check(android.os.Build.VERSION.SDK_INT >= 31) { "unsupported_operation" }
                    realtime = GatewayRealtimeScreen(command)
                }
                if (command.parameters["captureBackend"] == "projection") {
                    check(separateVideo && realtimeControl == null && admitted()) { "unsupported_operation" }
                    usesProjection = true
                    val captureToken = checkNotNull(realtime).token
                    own(CompositedCaptureProvider.bind(context, captureToken, { !closed.get() && admitted() }) { close() })
                    val sender = own(RelayGoogleScreenSender(context, null, projectionOnly = true, localOnly = localOnly) { value ->
                        !closed.get() && signalSend?.invoke(value) == true
                    })
                    realtimeSender = sender
                    pauseVideo = sender::setVideoPaused
                    check(!closed.get()) { "unavailable" }
                    return
                }
                check(command.parameters["guard"] != true) { "unsupported_operation" }
                if (separateVideo) touchCoordinates = GatewayTouchCoordinates(
                    { GatewayTouchCoordinates.Geometry(0, 0) }, captureGeometry = { captureGeometry })
                val scid = java.security.SecureRandom().nextInt(Int.MAX_VALUE - 1) + 1
                val token = ByteArray(32).also(java.security.SecureRandom()::nextBytes)
                if (!audioOnly) {
                    ceiling = (command.parameters["bitRate"] as Number).toInt()
                    sizeCeiling = (command.parameters["maxSize"] as Number).toInt()
                    encoderBitrate = if (!separateVideo && internetRoute) minOf(ceiling, 4_500_000) else ceiling
                }
                val hash = serverAssetDigest.get { context.assets.open("screen-engine/scrcpy-server") }
                val privateInput = shellInput(command, scid, hash, token,
                    if (!audioOnly && !separateVideo) encoderBitrate else null)
                stage = 2
                val announced = java.util.concurrent.CompletableFuture<Int>()
                val bootstrapOutput = StringBuilder()
                fun output(chunk: ByteArray): Boolean {
                    if (!announced.isDone) {
                        synchronized(announced) {
                            check(bootstrapOutput.length + chunk.size <= 8192) { "size" }
                            bootstrapOutput.append(String(chunk, Charsets.UTF_8))
                            Regex("\\{\"gatewayPort\":([0-9]{1,5})\\}").find(bootstrapOutput)?.groupValues?.get(1)?.toInt()?.let {
                                require(it in 1..65535) { "invalid" }; announced.complete(it)
                            }
                        }
                    }
                    return false
                }
                val child = RetainedShellBrokerOwner.open(context, RetainedShellProtocol.CAPTURE, privateInput,
                    { !closed.get() && admitted() }, owner = { own(it) }, callerApproval = shellApproved)
                RelayExecution.gatewayReaders.execute {
                    closed.output({ child.read(::output) }) {
                        announced.completeExceptionally(IllegalStateException("unavailable")); close()
                    }
                }
                stage = 3
                val port = announced.get(6, TimeUnit.SECONDS)
                fun connect(lane: Int): Socket {
                    val socket = own(Socket())
                    return connectSocket(socket, port, token, lane) { owned.remove(it) }
                }
                val lanes = if (separateVideo) listOf(2) else if (audioOnly) listOf(1)
                    else if (command.parameters["audio"] == true) listOf(0, 1, 2) else listOf(0, 2)
                if (!audioOnly && !separateVideo) {
                    stage = 4
                    connectQuality = { connect(3) }
                    val peer = checkNotNull(connectQuality).invoke()
                    qualitySocket = peer
                    encoderControl = GatewayEncoderControl(peer.inputStream, peer.outputStream, ceiling)
                }
                firstLane = lanes.first()
                for (lane in lanes) {
                    stage = 5 + lane
                    val socket = connect(lane)
                    sockets[lane] = socket
                    if (lane == 2) control = socket
                }
                stage = 8
                val first = checkNotNull(sockets[firstLane]); first.soTimeout = 3000
                preamble = ByteArray(65)
                java.io.DataInputStream(first.inputStream).readFully(preamble)
                first.soTimeout = 0
                if (realtimeVideo) {
                    preamble = ByteArray(0)
                    val sender = RelayGoogleScreenSender(context, null, realtimeControl, localOnly = localOnly, onGeometry = ::captureGeometryChanged) { value ->
                        !closed.get() && signalSend?.invoke(value) == true
                    }
                    pauseVideo = sender::setVideoPaused
                    realtimeSender = own(sender)
                }
                check(!closed.get()) { "unavailable" }
            } catch (error: Exception) {
                val kind = when (error) {
                    is java.util.concurrent.TimeoutException, is java.net.SocketTimeoutException -> "timeout"
                    is SecurityException -> "permission"
                    is java.io.IOException -> "io"
                    else -> "unavailable"
                }
                RelayFailureDiagnostics.gateway(stage, kind)
                android.util.Log.w("RelayGateway", "prepare.failed.stage=$stage.kind=$kind")
                throw error
            }
        }
        override fun start(emit: (Int, ByteArray, Boolean) -> Boolean) {
            endEmission.set(emit)
            if (closed.get()) endEmission.getAndSet(null)?.invoke(terminalLane, ByteArray(0), true)
            if (preamble.isNotEmpty() && !resumeVideo) {
                val sent = emit(firstLane, preamble, false)
                if (!sent) closed.reason(GatewayCaptureTermination.lane(firstLane, 2))
                check(sent) { "unavailable" }
            }
            projectionAudio?.let { capture ->
                RelayExecution.gatewayReaders.execute {
                    closed.lane(1, capture::read, emit, ::pressure, ::close)
                }
            }
            sockets.forEach { (lane, socket) ->
                RelayExecution.gatewayReaders.execute {
                    val reader by lazy { if (resumeVideo && lane == 0) ResumableVideo(socket.inputStream, preamble) else null }
                    closed.lane(lane, { reader?.read(it)?.also {
                        videoFrameStartedNs = reader!!.createdNs; videoFrameReadNs = reader!!.readNs; videoFrameBytes = reader!!.frameBytes }
                        ?: socket.inputStream.read(it) }, emit, ::pressure, ::close)
                }
            }
        }
        override fun controlReceiptAsync(bytes: ByteArray, receivedAtNs: Long, expired: Boolean,
            completed: (Result<Unit>) -> Unit) {
            val cancelled = { completed(Result.failure(IllegalStateException("cancelled"))) }
            if (!inputRequests.submit("input", cancelled) { done ->
                try { completed(runCatching { controlReceipt(bytes, receivedAtNs, expired) }) }
                finally { done() }
            }) completed(Result.failure(IllegalStateException(if (closed.get()) "cancelled" else "busy")))
        }
        override fun control(bytes: ByteArray) {
            check(!closed.get()) { "cancelled" }
            if (bytes.firstOrNull()?.toInt() == ScreenVideoSuspension.TYPE) {
                require(bytes.size == 2 && bytes[1].toInt() in 0..1) { "invalid" }
                pauseVideo?.let { it(bytes[1].toInt() == 1); return }
            }
            check(!GatewayProtocol.isRetiredControl(bytes)) { "unsupported_operation" }
            val trace = InputCoordinateTrace.unwrap(bytes)
            val pointer = trace?.touch ?: bytes
            val mappedPointer = touchCoordinates?.let { checkNotNull(it.map(pointer)) { "expired" } } ?: pointer
            val mapped = trace?.wrap(mappedPointer) ?: mappedPointer
            if (bytes[0].toInt() == 16) {
                val name = String(bytes, 2, bytes.size - 2, Charsets.UTF_8)
                check(context.packageManager.getLaunchIntentForPackage(name) != null) { "not_found" }
            }
            val socket = checkNotNull(control) { "not_found" }
            val deadline = timers.schedule({
                closed.deadline(GatewayCaptureTermination.CONTROL_WRITE_DEADLINE) {
                    try { socket.close() } finally { RelayExecution.gatewayReaders.execute(::close) }
                }
            }, 1, TimeUnit.SECONDS)
            try {
                check(!closed.get()) { "cancelled" }
                socket.outputStream.write(mapped); socket.outputStream.flush()
            } finally { deadline.cancel(false) }
        }
        override fun qualityAsync(command: V2GatewayOperation, completed: (Result<V2GatewayResult>) -> Unit) {
            val cancelled = { completed(Result.failure(IllegalStateException("cancelled"))) }
            if (!onQualityQueue(cancelled) { completed(runCatching { quality(command) }) }) cancelled()
        }
        private fun onQualityQueue(cancelled: () -> Unit = {}, action: () -> Unit): Boolean =
            qualityRequests.submit("quality", cancelled) { done ->
                try { action() } finally { done() }
            }
        private fun <T> encoderOperation(action: (GatewayEncoderControl) -> T): T = try {
            if (encoderControl == null) {
                val peer = checkNotNull(connectQuality) { "unsupported_operation" }.invoke()
                qualitySocket = peer
                encoderControl = GatewayEncoderControl(peer.inputStream, peer.outputStream, ceiling)
                encoderBitrate = 0
            }
            action(checkNotNull(encoderControl))
        } catch (error: GatewayEncoderControl.Rejected) {
            throw error
        } catch (error: Exception) {
            qualitySocket?.let { runCatching { it.close() }; owned.remove(it) }
            qualitySocket = null; encoderControl = null
            throw IllegalStateException("unavailable", error)
        }
        override fun quality(command: V2GatewayOperation) = quality(command, fromMac = true)
        private fun quality(command: V2GatewayOperation, fromMac: Boolean): V2GatewayResult {
            val value = (command.parameters["bitRate"] as Number).toInt()
            require(value in 64000..ceiling) { "invalid" }
            check(!closed.get()) { "cancelled" }
            val size = (command.parameters["maxSize"] as? Number)?.toInt()
            if (size != null) require(size in 320..sizeCeiling) { "invalid" }
            val requestSync = command.parameters["requestKeyFrame"] == true
            var syncAccepted = true
            var admittedSize: Int? = null
            val (admitted, pressureSample) = pressure.afterApplied(requestSync) {
                val admitted = encoderOperation { peer ->
                    val admitted = if (size == null) {
                        if (value == encoderBitrate) encoderBitrate else peer.apply(value)
                    } else { admittedSize = peer.applySize(value, size); value }
                    encoderBitrate = admitted
                    routeBitrate.applied(admitted, fromMac)
                    if (requestSync) syncAccepted = syncFrame(peer)
                    admitted
                }
                check(syncAccepted) { "unavailable" }
                admitted
            }
            return V2GatewayResult(requestID = command.requestID, ok = true, resourceID = command.resourceID,
                bitRate = admitted.toLong(), backpressureMs = pressureSample, admittedMaxSize = admittedSize?.toLong())
        }
        override fun requestKeyFrame() {
            if (resumeVideo) freshness.recovery.recover() else queueSync { true }
        }
        private fun syncFrame(peer: GatewayEncoderControl): Boolean {
            if (resumeVideo) freshness.recovery.issued()
            return peer.requestKeyFrame()
        }
        private fun queueSync(current: () -> Boolean) {
            onQualityQueue {
                if (current()) runCatching { check(encoderOperation(::syncFrame)) { "unavailable" } }
            }
        }
        override fun routeChanged(internet: Boolean) {
            if (realtime != null || ceiling == 0) return
            onQualityQueue {
                val value = routeBitrate.changed(internet, encoderBitrate, ceiling)
                val result = runCatching { quality(V2GatewayOperation(requestID = java.util.UUID.randomUUID().toString(),
                    operation = V2HelperOperation.SCREENQUALITY, resourceID = resourceID,
                    parameters = mapOf("bitRate" to value.toLong(), "requestKeyFrame" to true)), fromMac = false) }
                android.util.Log.i("RelayIndependent", "quality.carrier internet=$internet targetBps=$value applied=${result.isSuccess}")
            }
        }
        @Synchronized override fun signal(value: org.json.JSONObject, send: (org.json.JSONObject) -> Boolean) {
            check(!closed.get()) { "cancelled" }
            checkNotNull(realtime) { "unsupported_operation" }.authorize(value)
            signalSend = send
            checkNotNull(realtimeSender) { "unavailable" }.handle(value)
        }
        override fun close() {
            closed.close {
                inputRequests.close(); qualityRequests.close(); connectQuality = null
                val emitEnd = endEmission.getAndSet(null)
                realtime?.let {
                    it.close()
                    if (!usesProjection) RelayScreenCaptureBridge.detach(it.token)
                }
                signalSend = null
                realtimeControl?.close(); realtimeControl = null
                realtimeSender = null; pauseVideo = null
                owned.forEach { runCatching { it.close() } }; owned.clear()
                runCatching { emitEnd?.invoke(terminalLane, ByteArray(0), true) }
            }
        }
    }
    companion object {
        private val serverAssetDigest = GatewayAssetDigest()
        private val timers = newDeadlineScheduler()
        internal fun shellInput(command: V2GatewayOperation, scid: Int, hash: String, token: ByteArray,
                                initialBitRate: Int?): ByteArray {
            val config = org.json.JSONObject(command.parameters).put("scid", "%08x".format(scid))
                .put("audioOnly", command.operation == V2HelperOperation.AUDIOSTART).put("sha256", hash)
            if (initialBitRate != null) config.put("initialBitRate", initialBitRate)
            if (command.parameters["media"] == ResumableVideo.FORMAT) config.remove("media")
            config.put("gatewayToken", token.joinToString("") { "%02x".format(it) })
            val body = config.toString().toByteArray(Charsets.UTF_8)
            return ByteBuffer.allocate(4 + body.size).putInt(body.size).put(body).array()
        }
        internal fun connectSocket(socket: Socket, port: Int, token: ByteArray, lane: Int,
                                   failed: (Socket) -> Unit): Socket {
            try {
                socket.connect(InetSocketAddress("127.0.0.1", port), 2000)
                socket.tcpNoDelay = true; socket.soTimeout = 3000
                socket.outputStream.write(token); socket.outputStream.write(lane); socket.outputStream.flush()
                check(socket.inputStream.read() == 1) { "unavailable" }
                socket.soTimeout = if (lane == 3) 1000 else 0
                return socket
            } catch (error: Exception) {
                runCatching { socket.close() }
                failed(socket)
                throw error
            }
        }
        internal fun newDeadlineScheduler() = ScheduledThreadPoolExecutor(1) {
            Thread(it, "gateway-deadlines").apply { isDaemon = true }
        }.apply { setRemoveOnCancelPolicy(true) }
    }
}
