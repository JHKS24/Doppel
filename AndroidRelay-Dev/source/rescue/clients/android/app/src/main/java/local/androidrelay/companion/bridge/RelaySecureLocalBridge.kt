package local.androidrelay.companion.bridge

import android.content.Context
import android.os.ParcelFileDescriptor
import local.androidrelay.companion.relay.*
import local.androidrelay.companion.protocolv2.*
import local.androidrelay.companion.protocol.RelayMessageKind
import local.androidrelay.companion.product.ProductRuntime
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

internal enum class LocalBridgeCarrier(val argument: String, val kind: PathManager.Kind) {
    USB("usb", PathManager.Kind.USB), WIRELESS_ADB("wireless-adb", PathManager.Kind.WIRELESS_ADB);
    companion object {
        fun parse(value: String?): LocalBridgeCarrier? = value?.let { text ->
            requireNotNull(entries.firstOrNull { it.argument == text }) { "invalid" }
        }
    }
}

internal object RelaySecureLocalBridge {
    fun open(context: Context, shellBootstrap: android.os.IBinder? = null, pairingID: String? = null,
        carrier: LocalBridgeCarrier? = null): ParcelFileDescriptor {
        var pair: Array<ParcelFileDescriptor>? = null
        var closeOnFailure: (() -> Unit)? = null
        val bootstrapLease = java.util.concurrent.atomic.AtomicReference<java.io.Closeable?>()
        val preparationObservation = java.util.concurrent.atomic.AtomicReference<java.io.Closeable?>()
        try {
            val config = checkNotNull(pairingID?.let { RelayConfigurationStore.loadPairing(context, it) }
                ?: if (pairingID == null) RelayConfigurationStore.load(context)?.let {
                    RelayConfigurationStore.loadPairing(context, it.pairingID)
                } else null) { "unavailable" }
            if (!local.androidrelay.companion.product.ProductSettings(context).connected) return RemoteResumeBridge.open(context, config)
            val route = RelayPhoneSessions.ownerID()
            var session = RelayPhoneSessions.acquire(context, config, route, V2Transport.LOCAL)
            pair = ParcelFileDescriptor.createSocketPair()
            val own = pair[0]
            val input = ParcelFileDescriptor.AutoCloseInputStream(own)
            val output = ParcelFileDescriptor.AutoCloseOutputStream(ParcelFileDescriptor.dup(own.fileDescriptor))
            val stopped = AtomicBoolean()
            val inbound = RelaySerialQueue(RelayExecution.inbound)
            val controlToken = "approved-local/" + route
            var removeSessionClose: (() -> Unit)? = null
            var statusListener: (() -> Unit)? = null
            var statusSignal: BridgeStatusSignal? = null
            var callListener: ((V2Event) -> Unit)? = null
            val scheduled = AtomicBoolean()
            val worker = Executors.newSingleThreadExecutor { task -> Thread(task, "secure-local-write").apply { isDaemon = true } }
            val observer = RelayEventObserver(context)
            android.os.Handler(android.os.Looper.getMainLooper()).post { if (!stopped.get()) observer.start() }
            lateinit var egress: RelayEgress
            fun stop(reason: String) {
                if (!stopped.compareAndSet(false, true)) return
                preparationObservation.getAndSet(null)?.close()
                bootstrapLease.getAndSet(null)?.close()
                runCatching { android.util.Log.w("RelayRecovery", "local.closed.reason=$reason") }
                runCatching { input.close() }; runCatching { output.close() }
                inbound.close(); worker.shutdownNow()
                statusSignal?.close()
                statusListener?.let(local.androidrelay.companion.product.ProductSignals::removeListener)
                callListener?.let(local.androidrelay.companion.product.ProductSignals::removeCallListener)
                removeSessionClose?.invoke(); removeSessionClose = null
                android.os.Handler(android.os.Looper.getMainLooper()).post { observer.stop() }
                session.physicalRouteClosed(route)
                egress.close()
                if (!session.ready && !session.closed) session.close()
            }
            closeOnFailure = { stop("setup_failed") }
            bootstrapLease.set(shellBootstrap?.let {
                local.androidrelay.companion.adb.ApprovedLocalShellBootstrap.register(it) {
                    !stopped.get() && RelayPhoneSessions.isCurrent(session) &&
                        local.androidrelay.companion.adb.OnDeviceAdb.gatewayApproved(context, config)
                }
            })
            if (stopped.get()) bootstrapLease.getAndSet(null)?.close()
            fun wake() {
                if (!scheduled.compareAndSet(false, true) || stopped.get()) return
                try { worker.execute {
                    scheduled.set(false)
                    egress.drain()
                } } catch (_: java.util.concurrent.RejectedExecutionException) { }
            }
            fun writeFrame(bytes: ByteArray): Boolean {
                if (stopped.get()) return false
                return try {
                    SecureBridgeFrames.write(output, bytes)
                    session.rekeyNotice()?.let { SecureBridgeFrames.write(output, it) }
                    true
                }
                catch (_: Exception) { stop("write_failed"); false }
            }
            egress = RelayEgress({ 0 }, ::writeFrame, android.os.SystemClock::elapsedRealtime, ::wake, {
                stop(when (it) {
                    "egress_timeout", "egress_overflow", "egress_encode_failed", "egress_size", "egress_rejected" -> it
                    else -> "egress_failed"
                })
            })
            session.paths?.add(route, carrier?.kind ?: if (context.registerReceiver(null,
                android.content.IntentFilter("android.hardware.usb.action.USB_STATE"))?.getBooleanExtra("connected", false) == true)
                PathManager.Kind.USB else PathManager.Kind.WIRELESS_ADB,
                send = { !stopped.get() && egress.offer(it) }, close = { stop("path_down") }, wakeSenders = egress::wakeSenders)
            fun send(message: V2Wire, kind: V2RecordKind): Boolean = session.send(message, kind)
            fun bindSessionClose() {
                removeSessionClose?.invoke(); removeSessionClose = null
                val owner = session
                val remove = owner.onClose {
                    if (session === owner && owner.reason !in setOf("session_replaced", "session_recovery", "rekey_required")) stop("session_closed")
                }
                if (stopped.get()) remove() else removeSessionClose = remove
            }
            bindSessionClose()
            statusSignal = BridgeStatusSignal({ task -> if (!session.queues.snapshot { task() }) throw java.util.concurrent.RejectedExecutionException() }) {
                val current = session
                if (!stopped.get() && current.ready && current.paths?.isCurrent(route) == true) {
                    RelayPublicationPass(RelayPublicationHealth::failed).run(V2Domain.DEVICE) {
                        val api = local.androidrelay.companion.product.ProductAPI(context)
                        val observation = RelayObservations.begin(V2Domain.DEVICE)
                        val value = api.platform.readStatus(false, includeBluetooth = "bluetoothAudioV2" !in current.channel.negotiatedCapabilities)
                        api.augmentStatusV2(value, current.channel.negotiatedCapabilities.toSet())
                        api.augmentHelperStatusV2(value, config.pairingID) {
                            !stopped.get() && session === current && current.ready && current.paths?.isCurrent(route) == true
                        }
                        val snapshot = RelayObservations.snapshot(observation, local.androidrelay.companion.product.ProductJSON.objectValue(value))
                        if (!stopped.get() && session === current && current.paths?.isCurrent(route) == true)
                            current.send(V2JSON.encode(snapshot), V2RecordKind.SNAPSHOT, RelaySendPriority.SNAPSHOT, "status")
                    }
                }
            }
            statusListener = { statusSignal?.changed() }
            local.androidrelay.companion.product.ProductSignals.addListener(checkNotNull(statusListener))
            fun call(event: V2Event) {
                if (stopped.get() || session.paths?.isCurrent(route) != true || !session.ready || "sequencedSnapshots" !in session.channel.negotiatedCapabilities ||
                    !local.androidrelay.companion.product.ProductSettings(context).allows("calls")) return
                session.queues.event {
                    if (!stopped.get()) send(event.forCapabilities(session.channel.negotiatedCapabilities).copy(observation = RelayObservations.publisher.delivery(
                        event.observation, android.os.SystemClock.elapsedRealtime(), false)), V2RecordKind.EVENT)
                }
            }
            callListener = ::call
            local.androidrelay.companion.product.ProductSignals.addCallListener(checkNotNull(callListener))
            val endpoint = RelaySecureLocalEndpoint(session, route, { !stopped.get() },
                { egress.offer(it, RelaySendPriority.INPUT_CONTROL) }, ::send, { if (RelayPhoneSessions.isPrimary(session)) ProductRuntime.markMacSeen() }, {
                    local.androidrelay.companion.product.AccessibilityUpdateRecovery.macArrived()
                    statusSignal?.changed()
                    if (RelayPhoneSessions.isCurrent(session) && local.androidrelay.companion.adb.OnDeviceAdb.gatewayApproved(context, config)) {
                        if (shellBootstrap != null) {
                            val observation = local.androidrelay.companion.adb.RetainedShellBrokerOwner.prepareAsync(context) {
                                if (!stopped.get() && RelayPhoneSessions.isCurrent(session) &&
                                    local.androidrelay.companion.adb.OnDeviceAdb.gatewayApproved(context, config) &&
                                    "typedDiagnostics" in session.channel.negotiatedCapabilities) {
                                    send(V2Diagnostic(category = V2DiagnosticCategory.BRIDGE,
                                        event = V2DiagnosticEvent.COUNTER, code = 955_000_031,
                                        count = 1, lane = -1, byteCount = 0, lastFailureAgeSeconds = 0), V2RecordKind.DIAGNOSTIC)
                                }
                            }
                            preparationObservation.getAndSet(observation)?.close()
                            if (stopped.get()) preparationObservation.getAndSet(null)?.close()
                        }
                    }
                    if (local.androidrelay.companion.product.ProductSettings(context).allows("calls")) session.queues.event {
                        RelayPublicationPass(RelayPublicationHealth::failed).run(V2Domain.CALLS) { call(RelayCallStateReader.observe(context)) }
                    }
                },
                bound = { if (session !== it) { session = it; bindSessionClose() } }, candidateFactory = { RelayPhoneSessions.candidate(context, checkNotNull(RelayConfigurationStore.loadPairing(context, config.pairingID)) { "unavailable" }, RelayPhoneSessions.ownerID(), V2Transport.LOCAL) })
            Thread({
                var receiveStage = 1
                try {
                    inbound.submit { runCatching { endpoint.start() }.onFailure { stop("start_failed") } }
                    while (!stopped.get()) {
                        receiveStage = 2
                        val frame = SecureBridgeFrames.read(input) ?: break
                        receiveStage = 3
                        inbound.submit { runCatching { endpoint.accept(frame) }.onFailure { stop("receive_failed") } }
                    }
                } catch (error: Exception) {
                    val headerReasons = setOf("record_magic", "record_direction", "record_session", "record_reserved", "record_channel", "record_length")
                    val code = V2ErrorCode.entries.firstOrNull { it.wire == error.message }?.wire
                        ?: error.message?.takeIf { it in headerReasons } ?: "invalid"
                    val kind = when (error) {
                        is java.io.EOFException -> "eof"
                        is java.io.IOException -> "io"
                        is SecurityException -> "security"
                        is IllegalArgumentException -> "argument"
                        is IllegalStateException -> "state"
                        else -> "other"
                    }
                    runCatching { android.util.Log.w("RelayRecovery", "local.receive.failed.stage=$receiveStage.kind=$kind.code=$code") }
                    stop("receive_$code")
                } finally { stop("eof") }
            }, "secure-local-read").apply { isDaemon = true; start() }
            return pair[1]
        } catch (error: Exception) {
            preparationObservation.getAndSet(null)?.close()
            bootstrapLease.getAndSet(null)?.close()
            closeOnFailure?.let { runCatching { it() } }
            pair?.forEach { runCatching { it.close() } }
            throw error
        }
    }
}
