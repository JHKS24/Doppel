package local.androidrelay.companion.relay

import android.content.Context
import android.util.Log
import android.view.Surface
import local.androidrelay.companion.product.ProductSettings
import org.json.JSONObject
import org.webrtc.*
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

internal class RelayGoogleScreenSender(
    private val context: Context,
    private val relay: RelayWebSocketClient?,
    private val gatewayControl: GatewayRealtimeControl? = null,
    private val projectionOnly: Boolean = false,
    private val localOnly: Boolean = false,
    private val onGeometry: (IntArray) -> Unit = {},
    private val send: (JSONObject) -> Boolean,
) : java.io.Closeable {
    private val worker = RelayExecution.video
    private val closed = AtomicBoolean()
    private val policyGeneration = ScreenSharingRevocation.register(this) { close() }
    private var active: Session? = null
    private var videoPaused = false

    fun setVideoPaused(paused: Boolean) {
        worker.execute {
            if (closed.get()) return@execute
            videoPaused = paused
            active?.setVideoPaused(paused)
        }
    }

    fun handle(value: JSONObject) {
        if (closed.get() || !ScreenSharingRevocation.current(policyGeneration) || !ProductSettings(context).allows("screen")) return
        runCatching { worker.execute {
            if (closed.get()) return@execute
            val id = value.optString("session")
            if (!id.matches(UUID_PATTERN) || value.optString("format") != FORMAT) return@execute
            try {
                when (value.optString("type")) {
                    "offer" -> {
                        require(ProductSettings(context).allows("screen"))
                        if (active?.id == id) return@execute
                        val session = Session(id, value)
                        active?.let { previous ->
                            check(!previous.ownsCapture) { "capture_busy" }
                            session.acquireCapture()
                            previous.close()
                        }
                        active = session; session.start()
                    }
                    "candidate" -> active?.takeIf { it.id == id }?.candidate(value)
                    "stop" -> if (active?.id == id) { active?.close(); active = null }
                    "refresh" -> active?.takeIf { it.id == id }?.refresh()
                    "bitrate" -> active?.takeIf { it.id == id }?.bitrate(value)
                }
            } catch (failure: Exception) {
                Log.w(TAG, "video.failed.${failure.javaClass.simpleName}")
                signal(id, "failed", JSONObject().put("reason", "video_unavailable"))
                active?.takeIf { it.id == id }?.let { it.close(); if (active === it) active = null }
            }
        } }
    }

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        ScreenSharingRevocation.remove(this)
        runCatching { worker.execute { active?.close(); active = null } }
    }

    private fun signal(id: String, type: String, value: JSONObject = JSONObject()) {
        if (!closed.get() && ScreenSharingRevocation.current(policyGeneration) && ProductSettings(context).allows("screen"))
            send(value.put("format", FORMAT).put("session", id).put("type", type))
    }

    private inner class Session(val id: String, private val offer: JSONObject) : RelayGoogleControlTransport {
        override val generation: String get() = id
        override val token = offer.getString("token").also { require(it.matches(Regex("[0-9a-f]{64}"))) }
        private val progressV2 = offer.optInt("captureProgressVersion") == 2
        private var captureLease: RelayScreenCaptureBridge.Lease? = null
        val ownsCapture: Boolean get() = captureLease?.isCurrent == true
        private var captureGeometryObservation: java.io.Closeable? = null
        private val capture: RelayScreenCaptureBridge.Lease get() = checkNotNull(captureLease) { "capture_lease_missing" }
        private val geometryMonitor = CaptureGeometryMonitor({ capture.geometry() }, android.os.SystemClock::elapsedRealtime)
        private val refreshPolicy = CaptureRefreshPolicy()
        private val maxSize = offer.getInt("maxSize").also { require(it in 320..2560) }
        private val fps = offer.getInt("fps").also { require(it in 5..60) }
        private val bitRate = offer.getInt("bitrate").also { require(it in 100_000..30_000_000) }
        private val adaptation = GoogleVideoAdaptation(maxSize, android.os.SystemClock.elapsedRealtime(), fps)
        private var egl: EglBase? = null
        private var factory: PeerConnectionFactory? = null
        private var peer: PeerConnection? = null
        private var source: VideoSource? = null
        private var track: VideoTrack? = null
        private var videoSender: RtpSender? = null
        @Volatile private var control: DataChannel? = null
        private val controlLock = Any()
        private var controlRegistered = false
        @Volatile private var texture: SurfaceTextureHelper? = null
        private var surface: Surface? = null
        private var geometry = intArrayOf()
        private var width = 0
        private var height = 0
        private var codec = "H264"
        private var remoteDescription = false
        private val candidates = mutableListOf<IceCandidate>()
        private var monitor: java.util.concurrent.ScheduledFuture<*>? = null
        private var setupTimeout: java.util.concurrent.ScheduledFuture<*>? = null
        private var ticks = 0
        private var connected = false
        private val recovery = CaptureRecovery()
        private val realCapture = CaptureFrameCounter()
        private val framesCaptured = AtomicLong()
        private val lastCaptureTime = AtomicLong()
        private val controlFramesReceived = AtomicLong()
        @Volatile private var stopped = false
        private val visibility = VideoProductionSuspension(videoPaused, suspendProduction = {
            setVideoEncodingActive(false)
            captureLease?.stop()
            source?.capturerObserver?.onCapturerStopped()
            val previous = texture; texture = null
            previous?.stopListening()
            surface?.release(); surface = null
            previous?.dispose()
        }, resumeProduction = {
            setVideoEncodingActive(true)
            source?.capturerObserver?.onCapturerStarted(true)
            if (connected) resize()
        })
        fun setVideoPaused(paused: Boolean) {
            if (!stopped) runCatching { visibility.setPaused(paused) }.onFailure { fail("capture_lost") }
        }
        private fun setVideoEncodingActive(active: Boolean) {
            val sender = videoSender ?: return
            val parameters = sender.parameters
            parameters.encodings.forEach { it.active = active }
            check(sender.setParameters(parameters)) { "video_encoding_state" }
        }
        fun bitrate(request: JSONObject) {
            val value = request.getInt("bitrate")
            val response = JSONObject().put("requestID", request.getString("requestID")).put("bitrate", value)
            val applied = runCatching {
                check(!stopped)
                val sender = checkNotNull(videoSender)
                val connection = checkNotNull(peer)
                val parameters = sender.parameters
                GoogleScreenBitrate.apply(value, parameters.encodings,
                    commit = { sender.setParameters(parameters) }, transport = connection::setBitrate)
            }.isSuccess
            if (!applied) response.put("reason", "unavailable")
            signal(id, "bitrateApplied", response)
        }
        private val displayManager = context.getSystemService(android.hardware.display.DisplayManager::class.java)
        private val displayListener = object : android.hardware.display.DisplayManager.DisplayListener {
            override fun onDisplayAdded(displayId: Int) = Unit
            override fun onDisplayRemoved(displayId: Int) = Unit
            override fun onDisplayChanged(displayId: Int) {
                if (displayId == android.view.Display.DEFAULT_DISPLAY) captureGeometryChanged()
            }
        }
        private fun captureGeometryChanged() = dispatch {
            val next = geometryMonitor.refresh()
            if (connected && GoogleCaptureGeometry.changed(geometry, next, projectionOnly)) visibility.whenVisible { resize(next) }
        }

        fun acquireCapture() {
            require(offer.getString("sdp").toByteArray().size <= 65_536)
            if (captureLease == null) captureLease = requireNotNull(RelayScreenCaptureBridge.acquire(token)) { "capture_lease_missing" }
        }
        fun start() {
            acquireCapture()
            if (projectionOnly && captureGeometryObservation == null)
                captureGeometryObservation = CompositedCaptureProvider.observeGeometry(token, ::captureGeometryChanged)
            initialize(context)
            val display = EglBase.create().also { egl = it }
            val encoders = HardwareVideoEncoderFactory(display.eglBaseContext, false, true)
            val desired = offer.optString("codec", "h264")
            val supported = encoders.supportedCodecs
            codec = supported.firstOrNull { it.name.equals(desired, true) }?.name
                ?: supported.firstOrNull { it.name.equals("H264", true) }?.name
                ?: error("hardware_codec_unavailable")
            val filtered = object : VideoEncoderFactory {
                override fun getSupportedCodecs() = supported.filter { it.name.equals(codec, true) }.toTypedArray()
                override fun createEncoder(info: VideoCodecInfo): VideoEncoder? = encoders.createEncoder(info)
            }
            val engine = PeerConnectionFactory.builder()
                .setFieldTrials(INTERACTIVE_PACING)
                .setVideoEncoderFactory(filtered)
                .setVideoDecoderFactory(DefaultVideoDecoderFactory(display.eglBaseContext))
                .createPeerConnectionFactory().also { factory = it }
            val config = PeerConnection.RTCConfiguration(if (localOnly) emptyList() else listOf(
                PeerConnection.IceServer.builder("stun:stun.cloudflare.com:3478").createIceServer()
            )).apply {
                sdpSemantics = PeerConnection.SdpSemantics.UNIFIED_PLAN
                bundlePolicy = PeerConnection.BundlePolicy.MAXBUNDLE
                rtcpMuxPolicy = PeerConnection.RtcpMuxPolicy.REQUIRE
                tcpCandidatePolicy = PeerConnection.TcpCandidatePolicy.DISABLED
                continualGatheringPolicy = PeerConnection.ContinualGatheringPolicy.GATHER_CONTINUALLY
            }
            val connection = requireNotNull(engine.createPeerConnection(config, observer)).also { peer = it }
            connection.setAudioPlayout(false); connection.setAudioRecording(false)
            val video = engine.createVideoSource(true).also { source = it }
            val videoTrack = engine.createVideoTrack("relay-screen", video).also { track = it }
            val sender = connection.addTrack(videoTrack, listOf("relay-screen")).also { videoSender = it }
            val parameters = sender.parameters
            parameters.degradationPreference = RtpParameters.DegradationPreference.MAINTAIN_RESOLUTION
            parameters.encodings.forEach {
                it.active = !visibility.paused
                it.maxBitrateBps = bitRate; it.minBitrateBps = 100_000; it.maxFramerate = fps
            }
            check(sender.setParameters(parameters))
            connection.setBitrate(100_000, minOf(4_000_000, bitRate), bitRate)
            updateGeometry(geometryMonitor.refresh())
            displayManager?.registerDisplayListener(displayListener, android.os.Handler(android.os.Looper.getMainLooper()))
            visibility.whenVisible { video.capturerObserver.onCapturerStarted(true) }
            connection.setRemoteDescription(sdpObserver(onSet = {
                remoteDescription = true
                candidates.forEach { connection.addIceCandidate(it) }; candidates.clear()
                connection.createAnswer(sdpObserver(onCreate = { answer ->
                    connection.setLocalDescription(sdpObserver(onSet = {
                        signal(id, "answer", JSONObject().put("sdp", answer.description).put("codec", codec)
                            .put("physicalWidth", geometry[0]).put("physicalHeight", geometry[1])
                            .put("stats", captureStats()).apply { if (progressV2) put("captureProgressVersion", 2) })
                    }), answer)
                }), MediaConstraints())
            }), SessionDescription(SessionDescription.Type.OFFER, offer.getString("sdp")))
            setupTimeout = worker.schedule({
                if (active === this && peer?.connectionState() != PeerConnection.PeerConnectionState.CONNECTED) fail("ice_timeout")
            }, 18, TimeUnit.SECONDS)
            monitor = worker.scheduleWithFixedDelay({
                if (stopped || active !== this) return@scheduleWithFixedDelay
                runCatching {
                    check(ProductSettings(context).allows("screen"))
                    visibility.whenVisible {
                        geometryMonitor.poll()?.let { next ->
                            if (connected && GoogleCaptureGeometry.changed(geometry, next, projectionOnly)) resize(next)
                        }
                        when (recovery.poll(android.os.SystemClock.elapsedRealtime(), realCapture.realFrames, displayState())) {
                            CaptureRecovery.Action.RECREATE -> resize(resetBudget = false)
                            else -> Unit
                        }
                    }
                    if (++ticks % 4 == 0) statistics()
                }.onFailure { fail("capture_lost") }
            }, 500, 500, TimeUnit.MILLISECONDS)
            Log.i(TAG, "video.started.codec=$codec.width=$width.height=$height.fps=$fps.ceiling=$bitRate")
        }

        private fun dispatch(action: () -> Unit) {
            if (!closed.get()) runCatching { worker.execute {
                if (!stopped && active === this) runCatching(action).onFailure { fail("engine_callback") }
            } }
        }
        private fun sdpObserver(onSet: () -> Unit = {}, onCreate: (SessionDescription) -> Unit = {}) = object : SdpObserver {
            override fun onCreateSuccess(value: SessionDescription) = dispatch { onCreate(value) }
            override fun onSetSuccess() = dispatch(onSet)
            override fun onCreateFailure(error: String) = dispatch { fail("sdp_create") }
            override fun onSetFailure(error: String) = dispatch { fail("sdp_set") }
        }
        private val observer = object : PeerConnection.Observer {
            override fun onIceCandidate(value: IceCandidate) = dispatch {
                try {
                    signal(id, "candidate", JSONObject().put("candidate", value.sdp)
                        .put("mid", value.sdpMid).put("mline", value.sdpMLineIndex))
                } catch (error: Exception) {
                    if (!connected) throw error
                }
            }
            override fun onConnectionChange(value: PeerConnection.PeerConnectionState) = dispatch {
                when (value) {
                    PeerConnection.PeerConnectionState.CONNECTED -> {
                        setupTimeout?.cancel(false)
                        if (recovery.connected(android.os.SystemClock.elapsedRealtime(), realCapture.realFrames)) {
                            connected = true
                            visibility.whenVisible { resize() }
                            Log.i(TAG, "video.connected.srtp")
                        }
                    }
                    PeerConnection.PeerConnectionState.FAILED, PeerConnection.PeerConnectionState.CLOSED -> fail("peer_lost")
                    else -> Unit
                }
            }
            override fun onSignalingChange(value: PeerConnection.SignalingState) {}
            override fun onIceConnectionChange(value: PeerConnection.IceConnectionState) {}
            override fun onIceConnectionReceivingChange(value: Boolean) {}
            override fun onIceGatheringChange(value: PeerConnection.IceGatheringState) {}
            override fun onIceCandidatesRemoved(value: Array<IceCandidate>) {}
            override fun onAddStream(value: MediaStream) {}
            override fun onRemoveStream(value: MediaStream) {}
            override fun onDataChannel(value: DataChannel) = dispatch {
                val label = if (gatewayControl != null) GatewayRealtimeControl.LABEL else RelayGoogleControlContract.LABEL
                if ((relay == null && gatewayControl == null) || value.label() != label || control != null) {
                    value.close(); value.dispose()
                    return@dispatch
                }
                control = value
                value.registerObserver(controlObserver)
                controlStateChanged()
            }
            override fun onRenegotiationNeeded() {}
        }
        private val controlObserver = object : DataChannel.Observer {
            override fun onBufferedAmountChange(previousAmount: Long) = Unit
            override fun onStateChange() = dispatch { controlStateChanged() }
            override fun onMessage(buffer: DataChannel.Buffer) {
                if (!buffer.binary) { failed("control_text_frame"); return }
                val source = buffer.data.asReadOnlyBuffer()
                val maximum = if (gatewayControl == null) RelayGoogleControlContract.MAXIMUM_FRAME_BYTES else GatewayRealtimeControl.MAXIMUM_FRAME_BYTES
                if (source.remaining() !in 1..maximum) {
                    failed("control_frame_bounds"); return
                }
                val bytes = ByteArray(source.remaining()).also(source::get)
                dispatch {
                    controlStateChanged()
                    controlFramesReceived.incrementAndGet()
                    val accepted = gatewayControl?.offer(id, bytes) ?: (relay?.offerGoogleControl(this@Session, bytes) == true)
                    if (!accepted) fail("control_stale_frame")
                }
            }
        }
        private fun controlStateChanged() {
            val value = control ?: return
            when (value.state()) {
                DataChannel.State.OPEN -> if (!controlRegistered) {
                    val installed = gatewayControl?.attach(id, send = { bytes ->
                        synchronized(controlLock) {
                            val channel = control
                            channel != null && isOpen() && bytes.size <= GatewayRealtimeControl.MAXIMUM_FRAME_BYTES &&
                                channel.bufferedAmount() <= GatewayRealtimeControl.MAXIMUM_BUFFERED_BYTES - bytes.size &&
                                channel.send(DataChannel.Buffer(java.nio.ByteBuffer.wrap(bytes), true))
                        }
                    }, open = { isOpen() }) ?: (relay?.installGoogleControl(this) == true)
                    if (!installed) { fail("control_registration") }
                    else {
                        controlRegistered = true
                        Log.i(TAG, "control.connected.label=${value.label()}")
                    }
                }
                DataChannel.State.CLOSING, DataChannel.State.CLOSED -> if (!stopped) fail("control_lost")
                DataChannel.State.CONNECTING -> Unit
            }
        }

        override fun isOpen(): Boolean = !closed.get() && ScreenSharingRevocation.current(policyGeneration) &&
            !stopped && control?.state() == DataChannel.State.OPEN
        override fun bufferedAmount(): Long = synchronized(controlLock) { control?.bufferedAmount() ?: Long.MAX_VALUE }
        override fun send(frame: ByteArray): Boolean = synchronized(controlLock) {
            val value = control ?: return false
            isOpen() && value.send(DataChannel.Buffer(java.nio.ByteBuffer.wrap(frame), true))
        }
        override fun failed(reason: String) = dispatch { fail(reason) }
        private fun updateGeometry(next: IntArray) {
            require(next.size == 3 && next[0] in 64..8192 && next[1] in 64..8192)
            geometry = next
            if (!projectionOnly) onGeometry(next.copyOf())
            val fitted = requireNotNull(if (projectionOnly) GoogleCaptureGeometry.fitComposited(next[0], next[1], maxSize)
                else GoogleCaptureGeometry.fit(next[0], next[1], maxSize)) {
                "exact_capture_geometry_unavailable"
            }
            width = fitted.first
            height = fitted.second
            adaptOutput()
        }
        private fun resize(next: IntArray = geometryMonitor.refresh(), resetBudget: Boolean = true) {
            if (!projectionOnly && geometry.size == 3 && next.size == 3 &&
                geometry.take(2).sorted() != next.take(2).sorted()) {
                fail("geometry_changed"); return
            }
            val previousGeometry = geometry.copyOf()
            val oldTexture = texture
            val oldSurface = surface
            var candidateHelper: SurfaceTextureHelper? = null
            var candidateSurface: Surface? = null
            var rebound = false
            try {
                updateGeometry(next)
                val helper = requireNotNull(SurfaceTextureHelper.create("relay-screen-capture", egl!!.eglBaseContext))
                candidateHelper = helper
                val output = Surface(helper.surfaceTexture)
                candidateSurface = output
                helper.setTextureSize(width, height)
                helper.startListening { frame ->
                    if (!closed.get() && ScreenSharingRevocation.current(policyGeneration) && !stopped && !visibility.paused && texture === helper) {
                        val now = android.os.SystemClock.elapsedRealtime()
                        framesCaptured.incrementAndGet(); lastCaptureTime.set(now)
                        val real = realCapture.frame(helper.surfaceTexture.timestamp, now)
                        if (real && realCapture.generationFrames == 1L) dispatch {
                            if (texture === helper) statistics()
                        }
                        source?.capturerObserver?.onFrameCaptured(frame)
                    }
                }
                capture.start(output, width, height)
                rebound = true
                realCapture.newSurface()
                recovery.created(android.os.SystemClock.elapsedRealtime(), realCapture.realFrames, resetBudget)
                surface = output
                texture = helper
                runCatching { oldTexture?.stopListening() }
                runCatching { oldSurface?.release() }
                runCatching { oldTexture?.dispose() }
                refreshPolicy.replaced(android.os.SystemClock.elapsedRealtime())
                runCatching { helper.forceFrame() }
                statistics()
            } catch (error: Exception) {
                runCatching { candidateHelper?.stopListening() }
                runCatching { candidateSurface?.release() }
                runCatching { candidateHelper?.dispose() }
                if (oldTexture == null || rebound || error.message?.contains("capture_source_lost") == true) throw error
                updateGeometry(previousGeometry)
                refreshPolicy.replaced(android.os.SystemClock.elapsedRealtime())
                Log.w(TAG, "capture.replacement_failed.kept_previous")
            }
        }

        private fun outputSize() = requireNotNull(if (projectionOnly) GoogleCaptureGeometry.fitComposited(geometry[0], geometry[1], adaptation.currentSize)
            else GoogleCaptureGeometry.fitAdaptive(geometry[0], geometry[1], adaptation.currentSize, maxSize))

        private fun adaptOutput() {
            val output = outputSize()
            source!!.adaptOutputFormat(output.first, output.second, adaptation.currentFPS)
        }
        fun candidate(value: JSONObject) {
            val text = value.getString("candidate").also { require(it.toByteArray().size <= 4_096) }
            val mid = value.optString("mid").also { require(it.length <= 64) }
            val line = value.getInt("mline").also { require(it in 0..8) }
            val candidate = IceCandidate(mid, line, text)
            if (remoteDescription) peer?.addIceCandidate(candidate)
            else { require(candidates.size < 64); candidates.add(candidate) }
        }
        fun refresh() {
            if (stopped || !connected || visibility.paused) return
            val now = android.os.SystemClock.elapsedRealtime()
            val next = geometryMonitor.refresh()
            var rebound = false
            val action = refreshPolicy.refresh(now, GoogleCaptureGeometry.changed(geometry, next, projectionOnly),
                realCapture.generationFrames, realCapture.lastRealFrameAt, checkNotNull(surface), width, height,
                start = { output, w, h ->
                    try { capture.start(output, w, h); rebound = true }
                    catch (error: Exception) {
                        if (error.message?.contains("capture_source_lost") == true) throw error
                        Log.w(TAG, "capture.refresh_failed.kept_previous")
                    }
                }) { resize(next, resetBudget = realCapture.generationFrames > 0) }
            if (rebound) recovery.created(now, realCapture.realFrames, resetBudget = false)
            if (action != CaptureRefreshPolicy.Action.REPLACE) statistics()
        }
        private fun displayState(): String = when (context.getSystemService(android.hardware.display.DisplayManager::class.java)
            ?.getDisplay(android.view.Display.DEFAULT_DISPLAY)?.state) {
            android.view.Display.STATE_ON -> "on"
            android.view.Display.STATE_OFF -> "off"
            android.view.Display.STATE_DOZE -> "doze"
            android.view.Display.STATE_DOZE_SUSPEND -> "doze_suspend"
            else -> "unknown"
        }
        private fun captureStats(): JSONObject {
            val sample = realCapture.snapshot()
            return JSONObject()
            .put("realFramesCaptured", sample.realFrames)
            .apply { if (progressV2) {
                put("captureGeneration", sample.generation)
                put("generationFrames", sample.generationFrames)
            } }
            .put("lastRealFrameAgeMilliseconds", sample.lastRealFrameAt.takeIf { it > 0 }
                ?.let { android.os.SystemClock.elapsedRealtime() - it } ?: JSONObject.NULL)
            .put("displayState", displayState())
            .put("captureState", if (recovery.stalled) "capture_stalled" else "capturing")
        }
        private fun statistics() {
            val sampledPeer = peer ?: return
            val sampledGeneration = realCapture.generation
            val sampledGeometry = geometry.copyOf()
            val sampledCapture = captureStats()
            sampledPeer.getStats { report -> dispatch {
                if (stopped || peer !== sampledPeer || realCapture.generation != sampledGeneration ||
                    !geometry.contentEquals(sampledGeometry)) return@dispatch
                val members = report.statsMap.values.firstOrNull { it.type == "outbound-rtp" && it.members["kind"] == "video" }
                    ?.members.orEmpty()
                val value = sampledCapture
                for (key in listOf("framesEncoded", "framesSent", "packetsSent", "bytesSent", "targetBitrate",
                    "totalEncodeTime", "totalPacketSendDelay", "qpSum", "retransmittedPacketsSent",
                    "encoderImplementation", "qualityLimitationReason", "frameWidth", "frameHeight", "framesPerSecond")) {
                    members[key]?.let { value.put(key, it) }
                }
                val adjusted = adaptation.update(android.os.SystemClock.elapsedRealtime(),
                    (members["packetsSent"] as? Number)?.toDouble(),
                    (members["totalPacketSendDelay"] as? Number)?.toDouble(),
                    (members["targetBitrate"] as? Number)?.toDouble(),
                    GoogleCaptureGeometry.fit(geometry[0], geometry[1], maxSize)?.let { it.first * it.second })
                if (adjusted && !visibility.paused) {
                    adaptOutput(); texture?.forceFrame()
                }
                value.put("requestedMaxSize", maxSize)
                value.put("adaptedMaxSize", if (adaptation.currentSize == maxSize || outputSize() == (width to height)) maxSize else adaptation.currentSize)
                value.put("requestedMaxFPS", fps)
                value.put("adaptedMaxFPS", adaptation.currentFPS)
                adaptation.intervalQueueMillis?.let { value.put("intervalSendQueueMilliseconds", it) }
                value.put("pacingProfile", "interactive-scoped-v2")
                value.put("framesCaptured", framesCaptured.get())
                value.put("lastCaptureAgeMilliseconds", lastCaptureTime.get().takeIf { it > 0 }
                    ?.let { android.os.SystemClock.elapsedRealtime() - it } ?: 0)
                value.put("controlFramesReceived", controlFramesReceived.get())
                signal(id, "stats", JSONObject().put("stats", value).put("codec", codec).apply {
                    if (progressV2) { put("physicalWidth", sampledGeometry[0]); put("physicalHeight", sampledGeometry[1]) }
                })
            } }
        }
        private fun fail(reason: String) {
            if (stopped) return
            signal(id, "failed", JSONObject().put("reason", reason))
            Log.w(TAG, "video.failed.$reason")
            close(); if (active === this) active = null
        }
        fun close() {
            if (stopped) return
            stopped = true; monitor?.cancel(false); setupTimeout?.cancel(false)
            displayManager?.unregisterDisplayListener(displayListener)
            captureGeometryObservation?.close(); captureGeometryObservation = null
            relay?.removeGoogleControl(this)
            controlRegistered = false
            gatewayControl?.failed()
            control?.unregisterObserver()
            synchronized(controlLock) { control?.close(); control?.dispose(); control = null }
            captureLease?.close(); captureLease = null
            texture?.stopListening()
            peer?.close(); peer?.dispose(); peer = null
            videoSender = null
            track?.dispose(); track = null
            source?.capturerObserver?.onCapturerStopped(); source?.dispose(); source = null
            texture?.dispose(); texture = null
            surface?.release(); surface = null
            factory?.dispose(); factory = null
            egl?.release(); egl = null
        }
    }
    companion object {
        const val FORMAT = "google-video-v1"
        private const val TAG = "AndroidRelayMedia"
        private const val INTERACTIVE_PACING =
            "WebRTC-ProbingScreenshareBwe/2.5,50,80,40,-60,3/"
        private val UUID_PATTERN = Regex("[0-9a-f-]{36}")
        private var initialized = false
        @Synchronized private fun initialize(context: Context) {
            if (initialized) return
            PeerConnectionFactory.initialize(PeerConnectionFactory.InitializationOptions.builder(context.applicationContext)
                .setEnableInternalTracer(false).createInitializationOptions())
            initialized = true
        }
    }
}
