package local.androidrelay.companion.maccontrol

import local.androidrelay.companion.UiText

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import local.androidrelay.companion.permissions.PermissionCategory
import local.androidrelay.companion.permissions.PermissionOperation
import local.androidrelay.companion.permissions.PermissionRequestClock
import local.androidrelay.companion.permissions.PermissionRequestInput
import org.json.JSONObject
import java.util.UUID
import kotlin.math.roundToInt

data class MacControlUiState(
    val pairingID: String? = null,
    val permissionStateSupported: Boolean = false,
    val accessibilityGranted: Boolean? = null,
    val screenRecordingGranted: Boolean? = null,
    val notificationsSupported: Boolean = false,
    val mediaSupported: Boolean = false,
    val quickControlsSupported: Boolean = false,
    val connectionToken: String = "",
    val trackpadSupported: Boolean? = null,
    val trackpadError: MacControlRemoteError? = null,
    val connected: Boolean = false,
    val supported: Boolean = false,
    val lockSupported: Boolean? = null,
    val brightness: Double? = null,
    val brightnessError: MacControlRemoteError? = null,
    val volume: Double? = null,
    val muted: Boolean? = null,
    val volumeError: MacControlRemoteError? = null,
    val audioOutputSupported: Boolean? = null,
    val audioOutputs: List<MacControlOutputDevice> = emptyList(),
    val selectedOutputID: String? = null,
    val outputRevision: String? = null,
    val findMacSupported: Boolean? = null,
    val findMacEnabled: Boolean? = null,
    val findMacActive: Boolean = false,
    val findMacToken: String? = null,
    val busy: Set<MacControlAction> = emptySet(),
    val message: String = UiText.text("Mac 연결 필요"),
)

object MacControlClient {
    private var doppSupported = false
    private var doppRemindersSupported = false
    internal fun doppRemindersNudge() = typed(MacControlCommand(MacControlAction.DOPP_REMINDERS), {})
    internal fun doppUnavailable(): String? = when {
        !state.connected -> UiText.text("Mac에 연결한 뒤 새로고침하세요.")
        !doppSupported -> UiText.text("Doppel을 업데이트하고 Mac에 다시 연결하세요.")
        else -> null
    }
    internal fun doppRequest(query: DoppChatQuery, reply: (MacControlReply?) -> Unit) {
        typed(MacControlCommand(MacControlAction.DOPP_CHAT, dopp = query), reply)
    }
    private var helperSupported = false
    private var helperMinorValue=0
    private var helperPairingID: String? = null
    internal fun helperConnected(pairing: String) = helperPairingID == pairing && state.connected
    internal fun helperMinor(pairing:String)=if (helperAvailable(pairing)) helperMinorValue else 0
    internal fun helperAvailable(pairing: String) = helperSupported && helperConnected(pairing)
    internal fun helperRequest(input: local.androidrelay.companion.helper.HelperWireRequest, reply: (local.androidrelay.companion.helper.HelperWireReply?) -> Unit) {
        if (input.value.getInt("minor")>helperMinorValue) return reply(null)
        val action = MacControlAction.fromWire("helper" + input.value.getString("kind").replaceFirstChar(Char::uppercaseChar)) ?: return reply(null)
        typed(MacControlCommand(action, helper = input), { reply(it?.helper) })
    }
    private var permissionRequestsSupported = false
    private var deliveryClock:PermissionRequestClock?=null
    private var deliveryClockCalibration=false
    private var deliveryClockGeneration=Any()
    private val deliveryClockWaiters=mutableListOf<Pair<()->Unit,()->Unit>>()
    private var featureEnableLease: PhoneFeatureEnableGate.Lease? = null
    var lastFeatureEnableReply: MacControlReply? = null
        private set
    private const val COALESCE_MILLISECONDS = 140L
    private const val RESPONSE_TIMEOUT_MILLISECONDS = 10_000L
    private val handler = Handler(Looper.getMainLooper())
    private val listeners = LinkedHashSet<(MacControlUiState) -> Unit>()
    private val gate = MacControlReplyGate()
    private val coalescer = MacControlValueCoalescer()
    private val observation: MacControlObservation = MacControlObservation(schedule = { delay, task ->
        handler.postDelayed(task, delay)
        val cancel: () -> Unit = { handler.removeCallbacks(task) }
        cancel
    }, read = { requestState() })
    private val owner = MacControlSessionOwner()
    private var session = ""
    private var peerSession = ""
    private var sender: ((String, JSONObject) -> Boolean)? = null
    private var state = MacControlUiState()

    private data class Pending(val ticket: MacControlTicket, val timeout: Runnable, val trackpadReply: ((MacControlReply?) -> Unit)? = null)
    private val pending = mutableMapOf<String, Pending>()
    private var inputDelivery: MacTrackpadDelivery? = null
    private val retiringInputs = mutableListOf<Pair<String, MacTrackpadDelivery>>()

    private val sendBrightness = Runnable {
        coalescer.drain(MacControlAction.SET_BRIGHTNESS)?.let {
            send(MacControlCommand(MacControlAction.SET_BRIGHTNESS, value = it))
        }
    }
    private val sendVolume = Runnable {
        coalescer.drain(MacControlAction.SET_VOLUME)?.let {
            send(MacControlCommand(MacControlAction.SET_VOLUME, value = it))
        }
    }

    internal fun helperStatus(): Boolean = state.connected && state.supported

    fun connectionPending(token: String, isCurrent: () -> Boolean = { true }) = onMain {
        if (!isCurrent()) return@onMain
        if (session == token) return@onMain
        retirePending()
        session = token
        owner.authority = null
        peerSession = ""
        gate.beginSession(token)
        sender = null
        state = MacControlUiState(message = UiText.text("Mac 연결 중"))
        publish()
        local.androidrelay.companion.helper.HelperRuntime.existing()?.connectionChanged()
    }

    fun negotiated(
        token: String,
        format: String?,
        peer: String,
        capabilities: Set<String> = emptySet(),
        pairingID: String? = null, authority: Any? = null,
        isCurrent: () -> Boolean = { true },
        transportSend: (String, JSONObject, MacTrackpadAdmission?) -> Boolean,
    ) = onMain {
        if (!isCurrent()) return@onMain
        if (token != session) {
            retirePending(); session = token; peerSession = ""; gate.beginSession(token)
        }
        val supported = format == MacControlPolicy.FORMAT && peer.isNotEmpty()
        if (state.connected && state.supported == supported && peerSession == peer && state.pairingID == pairingID && owner.authority === authority) {
            return@onMain
        }
        retirePending()
        peerSession = peer
        owner.authority = authority
        gate.beginSession(token)

        sender = if (supported) { id, payload -> transportSend(id, payload, null) } else null
        featureEnableLease = PhoneFeatureEnableGate.capture(pairingID, token, capabilities, supported && authority != null)
        doppSupported = supported && pairingID != null && authority != null && "doppChatV1" in capabilities
        doppRemindersSupported = supported && pairingID != null && authority != null &&
            local.androidrelay.companion.product.DoppReminders.CAPABILITY in capabilities
        helperSupported = supported && "helperSyncV1" in capabilities
        helperMinorValue=if (helperSupported && "helperSyncV1Minor3" in capabilities) 3 else if (helperSupported && "helperSyncV1Minor2" in capabilities) 2 else if (helperSupported && "helperSyncV1Minor1" in capabilities) 1 else 0
        helperPairingID = pairingID
        permissionRequestsSupported = supported && pairingID != null && authority != null &&
            local.androidrelay.companion.permissions.PermissionRequestContract.CAPABILITY in capabilities
        if (pairingID != null && authority != null) {
            local.androidrelay.companion.permissions.MacPermissionRequests.negotiated(
                local.androidrelay.companion.permissions.PermissionRequestOwner(pairingID, peer, token, pairingID),
                permissionRequestsSupported, { session == token && peerSession == peer }) { input, deadline, done ->
                permissionRequest(input, deadline) { done(it?.permission) }
            }
        }
        if (supported) {
            var sequence = 0L
            inputDelivery = MacTrackpadDelivery(
                now = android.os.SystemClock::elapsedRealtime, wallNow = System::currentTimeMillis,
                schedule = { delay, task ->
                    val runnable = Runnable(task); handler.postDelayed(runnable, delay)
                    val cancel: () -> Unit = { handler.removeCallbacks(runnable) }
                    cancel
                },
                dispatch = ::onMain, blocked = { retiringInputs.isNotEmpty() || deliveryClockCalibration }, changed = ::updateObservation,
                send = { id, input, fallbackExpiry, admission ->
                    transportSend(id, MacControlJson.request(MacControlCommand(MacControlAction.TRACKPAD, input = input),
                        ++sequence, token, deliveryDeadline(MacControlAction.TRACKPAD) ?: fallbackExpiry), admission)
                })
        }
        state = MacControlUiState(
            pairingID = pairingID,
            permissionStateSupported = supported && local.androidrelay.companion.protocolv2.V2Capabilities.MAC_PERMISSION_STATE in capabilities,
            notificationsSupported = "macNotificationsV1" in capabilities,
            mediaSupported = "macMediaV1" in capabilities,
            quickControlsSupported = MacControlPolicy.QUICK_CONTROLS_CAPABILITY in capabilities,
            trackpadSupported = if ("macTrackpadV1" in capabilities) null else false,
            connected = true,
            supported = supported,
            message = if (supported) UiText.text("Mac 상태 확인 중") else UiText.text("Mac 앱 업데이트 필요"),
        )
        publish()
        fun ready() {
            if(token!=session || peer!=peerSession) return
            local.androidrelay.companion.helper.HelperRuntime.existing()?.let {
                if (helperSupported) it.peerChanged() else it.connectionChanged()
            }
            requestState()
        }
        if (supported && permissionRequestsSupported) calibrateDeliveryClock(token,peer,::ready)
        else if(supported) ready()
    }

    fun disconnected(token: String, authority: Any? = null) = onMain {
        if (token != session || !owner.accepts(authority)) return@onMain
        retirePending()
        sender = null
        session = ""
        owner.authority = null
        peerSession = ""
        gate.beginSession("")
        state = MacControlUiState(message = UiText.text("Mac 다시 연결 중"))
        publish()
        local.androidrelay.companion.helper.HelperRuntime.existing()?.connectionChanged()
    }

    fun addListener(listener: (MacControlUiState) -> Unit) = onMain {
        listeners += listener
        listener(state)
        updateObservation()
    }

    fun removeListener(listener: (MacControlUiState) -> Unit) = onMain {
        listeners -= listener
        updateObservation()
    }

    fun requestState(refreshPermissions: Boolean = false) = onMain {
        if (refreshPermissions) { state = state.withoutPermissionState(); publish() }
        updateObservation()
        if (observation.mayRead) {
            send(MacControlCommand(MacControlAction.GET_STATE))
        }
    }

    fun requestAudioOutputs() = onMain {
        if (state.audioOutputSupported != true) return@onMain
        if (pending.values.none { it.ticket.action in setOf(MacControlAction.GET_AUDIO_OUTPUTS, MacControlAction.SET_AUDIO_OUTPUT) }) {
            confirmedAudioOutputs = emptyList(); confirmedOutputRevision = null; confirmedSelectedOutputID = null
            state = confirmedState().withoutOutputInventory(); publish()
            send(MacControlCommand(MacControlAction.GET_AUDIO_OUTPUTS))
        }
    }
    fun setAudioOutput(id: String, revision: String) = onMain {
        if (state.audioOutputSupported == true) send(MacControlCommand(MacControlAction.SET_AUDIO_OUTPUT, outputID = id, outputRevision = revision))
    }
    private var requestedFindToken: String? = null
    fun findMac() = onMain {
        if (state.findMacSupported != true || state.findMacEnabled != true || state.findMacActive ||
            pending.values.any { it.ticket.action == MacControlAction.FIND_MAC }) return@onMain
        val token = UUID.randomUUID().toString().lowercase()
        requestedFindToken = token
        send(MacControlCommand(MacControlAction.FIND_MAC, findToken = token))
    }
    fun stopFindingMac() = onMain {
        val token = state.findMacToken ?: requestedFindToken ?: return@onMain
        if (state.findMacSupported == true) send(MacControlCommand(MacControlAction.STOP_FIND_MAC, findToken = token))
    }

    fun lock() = onMain { send(MacControlCommand(MacControlAction.LOCK)) }

    fun beginSliderInteraction(action: MacControlAction) = onMain {
        observation.beginInteraction(action)
    }
    fun setBrightness(value: Double, finished: Boolean) = onMain {
        val bounded = coalescer.stage(MacControlAction.SET_BRIGHTNESS, value) ?: return@onMain
        if (finished) observation.endInteraction(MacControlAction.SET_BRIGHTNESS)
        else observation.beginInteraction(MacControlAction.SET_BRIGHTNESS)
        state = state.copy(brightness = bounded, message = UiText.text("Mac 밝기 조절 중"))
        publish()
        handler.removeCallbacks(sendBrightness)
        if (finished) sendBrightness.run()
        else handler.postDelayed(sendBrightness, COALESCE_MILLISECONDS)
    }

    fun setVolume(value: Double, finished: Boolean) = onMain {
        val bounded = coalescer.stage(MacControlAction.SET_VOLUME, value) ?: return@onMain
        if (finished) observation.endInteraction(MacControlAction.SET_VOLUME)
        else observation.beginInteraction(MacControlAction.SET_VOLUME)
        state = state.copy(volume = bounded, message = UiText.text("Mac 소리 조절 중"))
        publish()
        handler.removeCallbacks(sendVolume)
        if (finished) sendVolume.run()
        else handler.postDelayed(sendVolume, COALESCE_MILLISECONDS)
    }

    fun setMuted(muted: Boolean) = onMain {
        send(MacControlCommand(MacControlAction.SET_VOLUME, muted = muted))
    }

    fun flushSliders() = onMain {
        observation.clearInteractions()
        handler.removeCallbacks(sendBrightness)
        handler.removeCallbacks(sendVolume)
        sendBrightness.run()
        sendVolume.run()
    }

    fun receive(token: String, replyTo: String?, payload: JSONObject?) {
        if (replyTo == null) return
        if(local.androidrelay.companion.relay.RelayPhoneSessions.receiveAuxiliaryMacControl(token,replyTo,payload)) return
        val decoded = payload?.let { runCatching { MacControlJson.decode(it) }.getOrNull() }
        onMain {
            if (token == session && inputDelivery?.receive(replyTo, decoded) == true) return@onMain
            if (retiringInputs.toList().any { it.first == token && it.second.receive(replyTo, decoded) }) return@onMain
            if (token != session) return@onMain
            val request = pending.remove(replyTo) ?: return@onMain
            handler.removeCallbacks(request.timeout)
            updateObservation()
            if (request.trackpadReply != null) {
                request.trackpadReply.invoke(if (request.ticket.action in MacControlPolicy.QUICK_CONTROLS)
                    payload?.let { runCatching { MacControlJson.decode(it, acknowledgement = true) }.getOrNull() } else decoded)
                return@onMain
            }
            if (!gate.accepts(request.ticket, session)) {
                updateBusy()
                return@onMain
            }
            if (request.ticket.action == MacControlAction.FIND_MAC) requestedFindToken = null
            if (request.ticket.action == MacControlAction.GET_STATE && !observation.mayApplySnapshot) {
                updateBusy(); publish(); return@onMain
            }
            if (decoded == null) {
                state = confirmedState().copy(message = UiText.text("Mac 응답 확인 실패"))
                if (request.ticket.action == MacControlAction.GET_STATE) state = state.withoutPermissionState()
                updateBusy()
                publish()
                return@onMain
            }
            if (!decoded.ok) {
                state = confirmedState().copy(message = errorMessage(decoded.error, request.ticket.action))
                if (request.ticket.action == MacControlAction.GET_STATE) state = state.withoutPermissionState()
                updateBusy()
                publish()
                return@onMain
            }
            if (request.ticket.action == MacControlAction.GET_STATE)
                state = state.withPermissionState(decoded.state)
            decoded.state?.let(::merge)
            state = confirmedState().copy(message = successMessage(request.ticket.action))
            updateBusy()
            publish()
        }
    }

    private var confirmedLockSupported: Boolean? = null
    private var confirmedBrightness: Double? = null
    private var confirmedBrightnessError: MacControlRemoteError? = null
    private var confirmedVolume: Double? = null
    private var confirmedMuted: Boolean? = null
    private var confirmedVolumeError: MacControlRemoteError? = null

    private var confirmedAudioOutputSupported: Boolean? = null
    private var confirmedAudioOutputs: List<MacControlOutputDevice> = emptyList()
    private var confirmedSelectedOutputID: String? = null
    private var confirmedOutputRevision: String? = null
    private var confirmedFindMacSupported: Boolean? = null
    private var confirmedFindMacEnabled: Boolean? = null
    private var confirmedFindMacActive: Boolean = false
    private var confirmedFindMacToken: String? = null
    fun trackpad(input: MacTrackpadInput, reply: (MacControlReply?) -> Unit) = onMain {
        val delivery = inputDelivery
        if (!state.connected || !state.supported || delivery == null) reply(null) else delivery.offer(input, reply)
    }
    fun mediaState(reply: (MacControlReply?) -> Unit) = typed(MacControlCommand(MacControlAction.MEDIA_STATE), reply)
    fun mediaCommand(input: MacMediaInput, reply: (MacControlReply?) -> Unit) = typed(MacControlCommand(MacControlAction.MEDIA_COMMAND, media = input), reply)
    fun companionUpdate(install: Boolean, reply: (MacControlReply?) -> Unit) =
        typed(MacControlCommand(if (install) MacControlAction.INSTALL_COMPANION_UPDATE else MacControlAction.CHECK_COMPANION_UPDATE), reply)
    fun notifications(input: MacNotificationInput, reply: (MacControlReply?) -> Unit) = typed(MacControlCommand(MacControlAction.NOTIFICATIONS, notifications = input), reply)
    val quickControlsBlocker: String? get() = when {
        !state.connected || !state.supported || sender == null -> UiText.text("Mac과 연결된 뒤에 다시 눌러 주세요")
        !state.quickControlsSupported -> UiText.text("Mac 앱을 업데이트하면 쓸 수 있어요")
        else -> null
    }
    fun quickControlsFailure(reply: MacControlReply?): String? = when {
        reply == null -> UiText.text("Mac이 응답하지 않아요")
        reply.ok -> null
        else -> errorMessage(reply.error, MacControlAction.SEND_CLIPBOARD_TO_PHONE)
    }
    fun pullClipboard(reply: (MacControlReply?) -> Unit) = typed(MacControlCommand(MacControlAction.SEND_CLIPBOARD_TO_PHONE), reply)
    fun phoneOff(seconds: Long, reply: (MacControlReply?) -> Unit) =
        typed(MacControlCommand(MacControlAction.PHONE_OFF, value = seconds.toDouble()), reply)
    fun enableAllFeatures() = enableAllFeatures {}
    fun enableAllFeatures(reply: (MacControlReply?) -> Unit) {
        val lease = featureEnableLease
        onMain {
            lastFeatureEnableReply = null
            val command = lease?.let { PhoneFeatureEnableGate.command(it, state.pairingID, session, state.connected) }
            if (command == null) { reply(null); return@onMain }
            typed(command, { result ->
                val completion = result?.takeIf { !it.ok || it.featureEnable != null }
                lastFeatureEnableReply = completion
                reply(completion)
            })
        }
    }
    fun permissionRequest(input: local.androidrelay.companion.permissions.PermissionRequestInput, commandDeadline: Long, reply: (MacControlReply?) -> Unit) =
        typed(MacControlCommand(MacControlAction.PERMISSION_REQUEST, permission = input), reply, commandDeadline)
    private fun calibrateDeliveryClock(token:String,peer:String,completed:()->Unit) {
        deliveryClock=null;deliveryClockCalibration=true;val generation=Any();deliveryClockGeneration=generation
        val probe=PermissionRequestInput(UUID.randomUUID().toString().lowercase(),PermissionCategory.MAC_ACCESSIBILITY,1,PermissionOperation.CLOCK)
        val started=SystemClock.elapsedRealtime()
        permissionRequest(probe,0) {reply->
            val current=deliveryClockGeneration===generation && token==session && peer==peerSession
            if(!current) return@permissionRequest
            deliveryClock=runCatching {
                PermissionRequestClock(probe,checkNotNull(reply?.permission),started,SystemClock.elapsedRealtime())
            }.getOrNull()
            if(deliveryClock==null) {
                handler.postDelayed({
                    if(deliveryClockGeneration===generation && token==session && peer==peerSession)
                        calibrateDeliveryClock(token,peer,completed)
                },500)
                return@permissionRequest
            }
            deliveryClockCalibration=false
            val waiting=deliveryClockWaiters.toList();deliveryClockWaiters.clear()
            completed();waiting.forEach {it.first()};inputDelivery?.resume()
        }
    }
    private fun waitForDeliveryClock(ready:()->Unit,cancel:()->Unit):Boolean {
        if(!deliveryClockCalibration) return false
        deliveryClockWaiters+=ready to cancel
        return true
    }
    private fun deliveryDeadline(action:MacControlAction):Long?=deliveryClock?.let {clock->
        runCatching {clock.deliveryDeadline(SystemClock.elapsedRealtime(),MacControlPolicy.requestLifetimeMilliseconds(action))}.getOrNull()
    }
    private fun typed(command: MacControlCommand, reply: (MacControlReply?) -> Unit, expiresAtEpochMilliseconds: Long? = null): Unit = onMain {
        if(expiresAtEpochMilliseconds==null && waitForDeliveryClock({typed(command,reply)},{reply(null)})) return@onMain
        if (MacControlPolicy.normalize(command) == null || !state.connected || !state.supported || sender == null || session.isEmpty() ||
            (command.action in setOf(MacControlAction.MEDIA_STATE, MacControlAction.MEDIA_COMMAND) && !state.mediaSupported) ||
            (command.action == MacControlAction.NOTIFICATIONS && !state.notificationsSupported) ||
            (command.action in MacControlPolicy.QUICK_CONTROLS && !state.quickControlsSupported) ||
            (command.action == MacControlAction.DOPP_CHAT && !doppSupported) ||
            (command.action == MacControlAction.DOPP_REMINDERS && !doppRemindersSupported) ||
            (command.action in MacControlPolicy.HELPERS && !helperSupported) ||
            (command.action == MacControlAction.PERMISSION_REQUEST && !permissionRequestsSupported) ||
            (command.action == MacControlAction.ENABLE_ALL_FEATURES && featureEnableLease == null) ||
            !MacTrackpadDeliveryPolicy.mayEnqueue(command.input, pending.values.count { it.trackpadReply != null })) { reply(null); return@onMain }
        val id = UUID.randomUUID().toString().lowercase()
        val ticket = gate.issue(command.action)
        val timeout = Runnable { pending.remove(id)?.trackpadReply?.invoke(null) }
        pending[id] = Pending(ticket, timeout, reply)
        if(command.action !in MacControlPolicy.LONG_INFERENCE_REPLIES) handler.postDelayed(timeout,
            if (command.action == MacControlAction.MEDIA_STATE) 15_000L else 5_000L)
        val wireDeadline=expiresAtEpochMilliseconds ?: deliveryDeadline(command.action)
        if (sender?.invoke(id, MacControlJson.request(command, ticket.ordinal, session, wireDeadline)) != true) {
            pending.remove(id); handler.removeCallbacks(timeout); reply(null)
        }
    }
    private fun send(command: MacControlCommand) {
        val normalized = MacControlPolicy.normalize(command) ?: return
        if(waitForDeliveryClock({send(normalized)},{})) return
        if (!MacControlPolicy.supports(normalized.action, state.audioOutputSupported, state.findMacSupported)) return
        val activeSender = sender
        if (!state.connected || !state.supported || activeSender == null || session.isEmpty()) {
            state = confirmedState().copy(message = UiText.text("Mac 연결 필요"))
            publish()
            return
        }
        val id = UUID.randomUUID().toString().lowercase()
        val ticket = gate.issue(normalized.action)
        pending.filterValues { it.ticket.action == normalized.action ||
            (normalized.action in setOf(MacControlAction.FIND_MAC, MacControlAction.STOP_FIND_MAC) &&
                it.ticket.action in setOf(MacControlAction.FIND_MAC, MacControlAction.STOP_FIND_MAC)) }.keys.toList().forEach { oldID ->
            pending.remove(oldID)?.let { handler.removeCallbacks(it.timeout) }
        }
        val timeout = Runnable {
            val current = pending.remove(id) ?: return@Runnable
            if (current.ticket.action == MacControlAction.FIND_MAC) requestedFindToken = null
            updateObservation()
            if (gate.accepts(current.ticket, session)) {
                state = confirmedState().copy(message = UiText.text("Mac 응답 시간 초과"))
                if (current.ticket.action == MacControlAction.GET_STATE) state = state.withoutPermissionState()
                updateBusy()
                publish()
            }
        }
        pending[id] = Pending(ticket, timeout)
        handler.postDelayed(timeout, RESPONSE_TIMEOUT_MILLISECONDS)
        state = state.copy(busy = pending.values.mapTo(mutableSetOf()) { it.ticket.action })
        publish()
        if (!activeSender(id, MacControlJson.request(normalized, ticket.ordinal, session, deliveryDeadline(normalized.action)))) {
            pending.remove(id)?.let { handler.removeCallbacks(it.timeout) }
            if (normalized.action == MacControlAction.FIND_MAC) requestedFindToken = null
            updateObservation()
            state = confirmedState().copy(message = UiText.text("요청 전송 실패"))
            if (normalized.action == MacControlAction.GET_STATE) state = state.withoutPermissionState()
            updateBusy()
            publish()
        }
    }

    private fun merge(patch: MacControlStatePatch) {
        if (patch.trackpadSupported.present) state = state.copy(trackpadSupported = patch.trackpadSupported.value, trackpadError = null)
        if (patch.trackpadError.present) state = state.copy(trackpadError = patch.trackpadError.value)
        if (patch.lockSupported.present) confirmedLockSupported = patch.lockSupported.value
        if (patch.brightness.present) {
            confirmedBrightness = patch.brightness.value
            confirmedBrightnessError = null
        }
        if (patch.brightnessError.present) {
            confirmedBrightnessError = patch.brightnessError.value
            if (patch.brightnessError.value != null) confirmedBrightness = null
        }
        if (patch.volume.present) {
            confirmedVolume = patch.volume.value
            confirmedVolumeError = null
        }
        if (patch.muted.present) confirmedMuted = patch.muted.value
        if (patch.volumeError.present) {
            confirmedVolumeError = patch.volumeError.value
            if (patch.volumeError.value != null) {
                confirmedVolume = null
                confirmedMuted = null
            }
        }
        if (patch.audioOutputSupported.present) confirmedAudioOutputSupported = patch.audioOutputSupported.value
        if (patch.audioOutputs.present) confirmedAudioOutputs = patch.audioOutputs.value ?: emptyList()
        if (patch.selectedOutputID.present) confirmedSelectedOutputID = patch.selectedOutputID.value
        if (patch.outputRevision.present) confirmedOutputRevision = patch.outputRevision.value
        if (patch.findMacSupported.present) confirmedFindMacSupported = patch.findMacSupported.value
        if (patch.findMacEnabled.present) confirmedFindMacEnabled = patch.findMacEnabled.value
        if (patch.findMacActive.present) confirmedFindMacActive = patch.findMacActive.value ?: false
        if (patch.findMacToken.present) confirmedFindMacToken = patch.findMacToken.value
        if (!confirmedFindMacActive) {
            confirmedFindMacToken = null
            if (patch.findMacActive.present && pending.values.none { it.ticket.action == MacControlAction.FIND_MAC }) requestedFindToken = null
        }
    }

    private fun confirmedState() = state.copy(
        audioOutputSupported = confirmedAudioOutputSupported,
        audioOutputs = confirmedAudioOutputs,
        selectedOutputID = confirmedSelectedOutputID,
        outputRevision = confirmedOutputRevision,
        findMacSupported = confirmedFindMacSupported,
        findMacEnabled = confirmedFindMacEnabled,
        findMacActive = confirmedFindMacActive,
        findMacToken = confirmedFindMacToken,
        lockSupported = confirmedLockSupported,
        brightness = if (observation.blocksField(MacControlAction.SET_BRIGHTNESS)) state.brightness else confirmedBrightness,
        brightnessError = if (observation.blocksField(MacControlAction.SET_BRIGHTNESS)) state.brightnessError else confirmedBrightnessError,
        volume = if (observation.blocksField(MacControlAction.SET_VOLUME)) state.volume else confirmedVolume,
        muted = if (observation.blocksField(MacControlAction.SET_VOLUME)) state.muted else confirmedMuted,
        volumeError = if (observation.blocksField(MacControlAction.SET_VOLUME)) state.volumeError else confirmedVolumeError,
    )

    private fun successMessage(action: MacControlAction): String = when (action) {
        MacControlAction.DOPP_CHAT, MacControlAction.DOPP_REMINDERS -> state.message
        MacControlAction.HELPER_SYNC, MacControlAction.HELPER_CONTEXT, MacControlAction.HELPER_APPLY,MacControlAction.HELPER_INFERENCE,MacControlAction.HELPER_INFERENCE_RESULT,MacControlAction.HELPER_INFERENCE_CANCEL -> ""
        MacControlAction.GET_STATE -> when {
            confirmedBrightnessError != null && confirmedVolumeError != null -> UiText.text("밝기, 소리 제어 사용 불가")
            confirmedBrightnessError != null -> UiText.text("화면 밝기 사용 불가")
            confirmedVolumeError != null -> UiText.text("소리 제어 사용 불가")
            else -> UiText.text("연결됨")
        }
        MacControlAction.LOCK -> UiText.text("Mac을 잠갔어요")
        MacControlAction.SET_BRIGHTNESS -> UiText.format("밝기 {0}", percent(confirmedBrightness))
        MacControlAction.SET_VOLUME -> UiText.format("소리 {0}", percent(confirmedVolume))
        MacControlAction.GET_AUDIO_OUTPUTS -> UiText.text("출력 장치를 확인했어요")
        MacControlAction.SET_AUDIO_OUTPUT -> UiText.text("Mac 출력 장치를 변경했어요")
        MacControlAction.FIND_MAC -> UiText.text(if (confirmedFindMacActive) "Mac에 찾기 알림을 보냈어요" else "Mac 찾기를 종료했어요")
        MacControlAction.STOP_FIND_MAC -> UiText.text("Mac 찾기를 종료했어요")
        MacControlAction.TRACKPAD -> UiText.text("연결됨")
        MacControlAction.MEDIA_STATE, MacControlAction.MEDIA_COMMAND -> UiText.text("미디어 상태 확인됨")
        MacControlAction.NOTIFICATIONS -> UiText.text("Mac 알림 확인됨")
        MacControlAction.ENABLE_ALL_FEATURES, MacControlAction.CHECK_COMPANION_UPDATE, MacControlAction.INSTALL_COMPANION_UPDATE, MacControlAction.PERMISSION_REQUEST,
        MacControlAction.SEND_CLIPBOARD_TO_PHONE, MacControlAction.PHONE_OFF -> state.message
    }

    private fun errorMessage(error: MacControlRemoteError?, action: MacControlAction): String = when (error) {
        MacControlRemoteError.INVALID_REQUEST -> UiText.text("잘못된 요청")
        MacControlRemoteError.STALE -> UiText.text(when (action) {
            MacControlAction.SET_AUDIO_OUTPUT -> "출력 장치 목록을 다시 열어 주세요"
            MacControlAction.FIND_MAC, MacControlAction.STOP_FIND_MAC -> "Mac 찾기는 잠시 후 다시 시도해 주세요"
            else -> "요청 시간 초과"
        })
        MacControlRemoteError.UNSUPPORTED -> UiText.text("지원하지 않는 제어")
        MacControlRemoteError.NO_INTERNAL_DISPLAY -> UiText.text("내장 화면 없음")
        MacControlRemoteError.NO_AUDIO_DEVICE -> UiText.text("출력 장치 없음")
        MacControlRemoteError.PERMISSION_DENIED -> UiText.text("Mac에서 거절됨")
        MacControlRemoteError.LEASE_BUSY -> UiText.text("다른 입력 사용 중")
        MacControlRemoteError.SECURE_INPUT -> UiText.text("보안 입력 사용 중")
        MacControlRemoteError.LOCKED -> UiText.text("Mac 잠김")
        MacControlRemoteError.CLIPBOARD_EMPTY -> UiText.text("Mac에서 먼저 복사해 주세요")
        MacControlRemoteError.SHARING_OFF -> UiText.text("Mac에서 클립보드 공유가 꺼져 있어요")
        MacControlRemoteError.EXECUTION_FAILED, null -> UiText.text("제어 실패")
    }

    private fun percent(value: Double?): String = value?.let { "${(it * 100).roundToInt()}%" } ?: UiText.text("확인 불가")

    private fun updateBusy() {
        state = state.copy(busy = pending.values.mapTo(mutableSetOf()) { it.ticket.action })
    }

    private fun retirePending() {
        deliveryClock = null
        deliveryClockCalibration = false
        deliveryClockGeneration=Any()
        val clockWaiters=deliveryClockWaiters.toList();deliveryClockWaiters.clear();clockWaiters.forEach {it.second()}
        lastFeatureEnableReply = null
        featureEnableLease = null
        helperSupported = false
        helperMinorValue=0
        helperPairingID = null
        permissionRequestsSupported = false
        local.androidrelay.companion.permissions.MacPermissionRequests.retire()
        val previousInput = inputDelivery
        inputDelivery = null
        if (previousInput != null) {
            val previous = session to previousInput
            retiringInputs += previous
            previousInput.retire {
                retiringInputs.remove(previous)
                if (inputDelivery != null) { inputDelivery?.resume(); publish() }
            }
        }
        observation.reset()
        handler.removeCallbacks(sendBrightness)
        handler.removeCallbacks(sendVolume)
        coalescer.clear()
        val retired = pending.values.toList()
        pending.clear()
        retired.forEach { handler.removeCallbacks(it.timeout); it.trackpadReply?.invoke(null) }
        confirmedLockSupported = null
        confirmedBrightness = null
        confirmedBrightnessError = null
        confirmedVolume = null
        confirmedMuted = null
        confirmedVolumeError = null
        confirmedAudioOutputSupported = null
        confirmedAudioOutputs = emptyList()
        confirmedSelectedOutputID = null
        confirmedOutputRevision = null
        confirmedFindMacSupported = null
        confirmedFindMacEnabled = null
        confirmedFindMacActive = false
        confirmedFindMacToken = null
        requestedFindToken = null
    }

    private fun updateObservation() {
        observation.update(listeners.isNotEmpty(), state.connected, state.supported,
            pending.values.mapTo(mutableSetOf()) { it.ticket.action }.apply {
                if ((inputDelivery?.pending ?: 0) > 0) add(MacControlAction.TRACKPAD)
            })
    }
    private fun publish() {
        state = state.copy(connectionToken = if (session.isEmpty()) "" else "$session/$peerSession")
        updateObservation()
        listeners.toList().forEach { it(state) }
    }

    private fun onMain(action: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) action() else handler.post { action() }
    }
}

internal object MacControlJson {
    fun request(command: MacControlCommand, sequence: Long, session: String, expiresAtEpochMilliseconds: Long? = null,
                nowEpochMilliseconds: Long = System.currentTimeMillis()): JSONObject = JSONObject().apply {
        put("format", MacControlPolicy.FORMAT)
        put("request", JSONObject().apply {
            put("action", command.action.wireValue)
            put("sequence", sequence)
            put("session", session)
            command.value?.let { put("value", it) }
            command.muted?.let { put("muted", it) }
            command.outputID?.let { put("outputID", it) }
            command.outputRevision?.let { put("outputRevision", it) }
            command.findToken?.let { put("findToken", it) }
            command.input?.let { input -> put("input", JSONObject().apply {
                put("token", input.token); put("operation", input.operation)
                input.dx?.let { put("dx", it) }; input.dy?.let { put("dy", it) }
                input.button?.let { put("button", it) }; input.down?.let { put("down", it) }; input.phase?.let { put("phase", it) }
            }) }
            command.media?.let { media -> put("media", JSONObject().apply {
                put("playerID", media.playerID); put("revision", media.revision); put("operation", media.operation); media.position?.let { put("position", it) }
            }) }
            command.notifications?.let { put("notifications", MacNotificationJson.request(it)) }
            command.dopp?.let { q ->
                put("dopp", JSONObject().apply {
                    q.cursor?.let { put("cursor", it) }
                    q.question?.let { put("question", it) }
                })
            }
            command.helper?.let { put("helper", it.value) }
            command.permission?.let { put("permission", JSONObject(it.toMap())) }
            put("expiresAtEpochMilliseconds", expiresAtEpochMilliseconds ?:
                (nowEpochMilliseconds + MacControlPolicy.requestLifetimeMilliseconds(command.action)))
        })
    }

    fun decode(payload: JSONObject, acknowledgement: Boolean = false): MacControlReply {
        val reply = payload.getJSONObject("reply")
        if (reply.has("dopp")) require(reply.keys().asSequence().toSet() == setOf("ok", "dopp"))
        if (reply.has("helper")) require(reply.keys().asSequence().toSet() == setOf("ok", "helper")) { "invalid_helper_reply" }
        val state = if (reply.has("state") && !reply.isNull("state")) {
            val value = reply.getJSONObject("state")
            require(value.keys().asSequence().toSet().all { it in setOf("lockSupported", "brightness", "brightnessError", "volume", "muted", "volumeError",
                "audioOutputSupported", "audioOutputs", "selectedOutputID", "outputRevision", "findMacSupported", "findMacEnabled", "findMacActive", "findMacToken", "trackpadSupported", "trackpadError", "mediaPlayers", "macNotifications", "companionUpdateVersion", "accessibilityGranted", "screenRecordingGranted") })
            MacControlStatePatch(
                accessibilityGranted = permissionBooleanField(value, "accessibilityGranted"),
                screenRecordingGranted = permissionBooleanField(value, "screenRecordingGranted"),
                companionUpdateVersion = if (!value.has("companionUpdateVersion")) MacControlField() else MacControlField(true, value.getLong("companionUpdateVersion")),
                macNotifications = MacNotificationJson.field(value),
                lockSupported = booleanField(value, "lockSupported"),
                brightness = doubleField(value, "brightness"),
                brightnessError = errorField(value, "brightnessError"),
                volume = doubleField(value, "volume"),
                muted = booleanField(value, "muted"),
                volumeError = errorField(value, "volumeError"),
                audioOutputSupported = booleanField(value, "audioOutputSupported"),
                audioOutputs = if (!value.has("audioOutputs")) MacControlField() else MacControlField(true,
                    value.getJSONArray("audioOutputs").let { array -> (0 until array.length()).map {
                        val row = array.getJSONObject(it); require(row.keys().asSequence().toSet() == setOf("id", "name"))
                        MacControlOutputDevice(row.getString("id"), row.getString("name")) } }),
                selectedOutputID = stringField(value, "selectedOutputID"), outputRevision = stringField(value, "outputRevision"),
                findMacSupported = booleanField(value, "findMacSupported"), findMacEnabled = booleanField(value, "findMacEnabled"),
                findMacActive = booleanField(value, "findMacActive"), findMacToken = stringField(value, "findMacToken"),
                trackpadSupported = booleanField(value, "trackpadSupported"), trackpadError = errorField(value, "trackpadError"),
                mediaPlayers = if (!value.has("mediaPlayers")) MacControlField() else MacControlField(true,
                    value.getJSONArray("mediaPlayers").let { array -> (0 until array.length()).map { index ->
                        val row = array.getJSONObject(index)
                        require(row.keys().asSequence().all { it in setOf("id", "name", "revision", "title", "artist", "playing", "position", "duration", "error") })
                        MacMediaPlayer(row.getString("id"), row.getString("name"), stringField(row, "revision").value,
                            stringField(row, "title").value, stringField(row, "artist").value, booleanField(row, "playing").value,
                            doubleField(row, "position").value, doubleField(row, "duration").value, errorField(row, "error").value)
                    } }),
            )
        } else null
        return requireNotNull(MacControlReplyParser.parse(MacControlReplyFields(
            format = payload.getString("format"),
            ok = reply.getBoolean("ok"),
            error = if (reply.has("error") && !reply.isNull("error")) reply.getString("error") else null,
            state = state,
            dopp = reply.optJSONObject("dopp")?.let { page ->
                val lines = page.optJSONArray("lines")?.let { rows ->
                    List(rows.length()) { idx ->
                        val line = rows.getJSONObject(idx)
                        DoppChatLine(line.getString("speaker"), line.getString("text"))
                    }
                }
                DoppChatPage(page.getString("cursor"), page.getString("provider"), page.getBoolean("working"), lines)
            },
            helper = reply.optJSONObject("helper")?.let { local.androidrelay.companion.helper.HelperWireReply(it) },
            featureEnable = if (reply.has("featureEnable") && !reply.isNull("featureEnable"))
                PhoneFeatureEnableResult.decode(reply.getJSONObject("featureEnable")) else null,
            permission = if (reply.has("permission") && !reply.isNull("permission"))
                local.androidrelay.companion.permissions.PermissionRequestSnapshot.fromMap(
                    local.androidrelay.companion.protocolv2.V2JSON.parse(reply.getJSONObject("permission").toString().toByteArray())) else null,
        ), acknowledgement)) { "Invalid Mac control reply" }
    }

    private fun stringField(value: JSONObject, key: String): MacControlField<String> =
        if (!value.has(key) || value.isNull(key)) MacControlField() else MacControlField(true, value.getString(key))

    private fun doubleField(value: JSONObject, key: String): MacControlField<Double> {
        if (!value.has(key) || value.isNull(key)) return MacControlField()
        return MacControlField(true, value.getDouble(key))
    }

    private fun booleanField(value: JSONObject, key: String): MacControlField<Boolean> {
        if (!value.has(key) || value.isNull(key)) return MacControlField()
        return MacControlField(true, value.getBoolean(key))
    }
    private fun permissionBooleanField(value: JSONObject, key: String): MacControlField<Boolean> {
        if (!value.has(key)) return MacControlField()
        val observed = value.get(key)
        require(observed is Boolean) { "invalid_permission_state" }
        return MacControlField(true, observed)
    }

    private fun errorField(value: JSONObject, key: String): MacControlField<MacControlRemoteError> {
        if (!value.has(key) || value.isNull(key)) return MacControlField()
        return MacControlField(true, requireNotNull(MacControlRemoteError.fromWire(value.getString(key))))
    }
}

internal fun MacControlUiState.withoutOutputInventory() = copy(audioOutputs = emptyList(), selectedOutputID = null, outputRevision = null)

internal fun MacControlUiState.withoutPermissionState() = copy(accessibilityGranted = null, screenRecordingGranted = null)

internal fun MacControlUiState.withPermissionState(patch: MacControlStatePatch?) = copy(
    accessibilityGranted = if (connected && supported && permissionStateSupported && patch?.accessibilityGranted?.present == true)
        patch.accessibilityGranted.value else null,
    screenRecordingGranted = if (connected && supported && permissionStateSupported && patch?.screenRecordingGranted?.present == true)
        patch.screenRecordingGranted.value else null,
)
