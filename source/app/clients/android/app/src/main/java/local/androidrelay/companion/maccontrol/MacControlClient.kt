package local.androidrelay.companion.maccontrol

import local.androidrelay.companion.UiText

import android.graphics.Bitmap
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

internal fun controlExecutionFailure(action: MacControlAction) =
    UiText.text(if (action == MacControlAction.SEND_CLIPBOARD_TO_PHONE) "폰에 복사됐는지 확인하지 못했어요" else "Mac을 조작하지 못했어요. 다시 시도해 주세요.")

data class MacControlUiState(
    val pairingID: String? = null,
    val permissionStateSupported: Boolean = false,
    val accessibilityGranted: Boolean? = null,
    val screenRecordingGranted: Boolean? = null,
    val notificationsSupported: Boolean = false,
    val mediaSupported: Boolean = false,
    val systemMediaSupported: Boolean = false,
    val mediaArtworkSupported: Boolean = false,
    val quickControlsSupported: Boolean = false,
    val clipboardHistorySupported: Boolean = false,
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
    val findScene: MacFindScene = if (findMacActive) MacFindScene.RINGING else MacFindScene.NONE,
    val findLid: MacFindLid = MacFindLid.UNKNOWN,
    val busy: Set<MacControlAction> = emptySet(),
    val message: String = UiText.text("Mac 연결 필요"),
    val lockMessage: String? = null,
    val adjustmentFailure: String? = null,
    val findPairingID: String? = null,
    val findMessage: String? = null,
    val findReport: MacFindReport? = null,
) {
    internal fun answered(action: MacControlAction, text: String) =
        copy(message = text, lockMessage = if (action == MacControlAction.LOCK) text else lockMessage)

    internal fun volumeCommand(value: Double, previous: Double?, finished: Boolean = true): MacControlCommand? {
        val level = (value * 100).roundToInt()
        val before = previous?.let { (it * 100).roundToInt() }
        if (!finished && level == before && MacControlAction.SET_VOLUME !in busy) return null
        return MacControlCommand(MacControlAction.SET_VOLUME,
            value = value, muted = if (muted == true && level > (before ?: 0)) false else null)
    }
}

object MacControlClient {
    private var doppSupported = false
    private var doppRemindersSupported = false
    internal fun doppRemindersNudge() = typed(MacControlCommand(MacControlAction.DOPP_REMINDERS), {})
    internal fun doppUnavailable(): String? = when {
        !state.connected -> UiText.text("Mac에 연결되면 대화를 불러와요.")
        !doppSupported -> UiText.text("Doppel을 업데이트하고 Mac에 다시 연결해 주세요.")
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
    private var featureEnableLease: PhoneFeatureEnableGate.Lease? = null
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
    private val finder = MacFindSession(
        now = System::currentTimeMillis,
        later = { delay, body ->
            val task = Runnable(body)
            handler.postDelayed(task, delay)
            val cancel: () -> Unit = { handler.removeCallbacks(task) }
            cancel
        },
        send = ::sendFind, inCall = MacFindRuntime::inCall, pendingStop = MacFindRuntime::pendingStop,
        save = MacFindRuntime::save, changed = ::publishFind,
    )
    private val covers = MacArtworkCache<Bitmap>()

    private data class Pending(val ticket: MacControlTicket, val timeout: Runnable, val callback: ((MacControlReply?) -> Unit)? = null,
        val artwork: MacArtworkRequest? = null)
    private val pending = mutableMapOf<String, Pending>()
    private var inputDelivery: MacTrackpadDelivery? = null
    private val retiringInputs = mutableListOf<Pair<String, MacTrackpadDelivery>>()

    private val lockWait = MacLockWait(
        now = SystemClock::elapsedRealtime,
        schedule = { delay, body ->
            val task = Runnable(body)
            handler.postDelayed(task, delay)
            val cancel: () -> Unit = { handler.removeCallbacks(task) }
            cancel
        },
        send = { request, lifetime -> send(MacControlCommand(MacControlAction.LOCK), lifetime, request) },
        offer = ::offerLock,
        ended = { text ->
            state = confirmedState().answered(MacControlAction.LOCK, text)
            updateBusy()
            publish()
        },
    )

    private val sendBrightness = Runnable {
        coalescer.drain(MacControlAction.SET_BRIGHTNESS)?.let {
            send(MacControlCommand(MacControlAction.SET_BRIGHTNESS, value = it))
        }
    }
    private val sendVolume = Runnable { drainVolume(finished = false) }
    private fun drainVolume(finished: Boolean) {
        val value = coalescer.drainVolume(finished) ?: return
        state.volumeCommand(value, confirmedVolume, finished)?.let { send(it) }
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
        state = MacControlUiState(message = UiText.text("Mac 연결 중"), busy = busyActions())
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
        reachable: () -> Boolean = { true },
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
        if (supported) {
            var sequence = 0L
            inputDelivery = MacTrackpadDelivery(
                now = android.os.SystemClock::elapsedRealtime, wallNow = System::currentTimeMillis,
                schedule = { delay, task ->
                    val runnable = Runnable(task); handler.postDelayed(runnable, delay)
                    val cancel: () -> Unit = { handler.removeCallbacks(runnable) }
                    cancel
                },
                dispatch = ::onMain, blocked = { retiringInputs.isNotEmpty() }, changed = ::updateObservation,
                send = { id, input, fallbackExpiry, admission ->
                    val deadline = deliveryDeadline(MacControlAction.TRACKPAD)
                    transportSend(id, MacControlJson.request(MacControlCommand(MacControlAction.TRACKPAD, input = input),
                        ++sequence, token, deadline ?: fallbackExpiry, macClockDeadline = deadline != null), admission)
                })
        }
        state = MacControlUiState(
            pairingID = pairingID,
            permissionStateSupported = supported && local.androidrelay.companion.protocolv2.V2Capabilities.MAC_PERMISSION_STATE in capabilities,
            notificationsSupported = "macNotificationsV1" in capabilities,
            mediaSupported = "macMediaV1" in capabilities,
            systemMediaSupported = local.androidrelay.companion.protocolv2.V2Capabilities.MAC_SYSTEM_MEDIA in capabilities,
            mediaArtworkSupported = local.androidrelay.companion.protocolv2.V2Capabilities.MAC_MEDIA_ARTWORK in capabilities,
            quickControlsSupported = MacControlPolicy.QUICK_CONTROLS_CAPABILITY in capabilities,
            clipboardHistorySupported = supported && pairingID != null && authority != null && ClipboardHistoryQuery.CAPABILITY in capabilities,
            trackpadSupported = if ("macTrackpadV1" in capabilities) null else false,
            connected = true,
            supported = supported,
            message = if (supported) UiText.text("Mac 상태 확인 중") else UiText.text("Mac 앱 업데이트 필요"),
            busy = busyActions(),
        )
        if (pairingID != null) lockWait.connected(pairingID)
        if (supported && pairingID != null && authority != null) {
            finder.connect(pairingID, local.androidrelay.companion.protocolv2.V2Capabilities.MAC_FIND in capabilities, reachable())
        }
        if (pairingID != null && authority != null) {
            local.androidrelay.companion.permissions.MacPermissionRequests.negotiated(
                local.androidrelay.companion.permissions.PermissionRequestOwner(pairingID, peer, token, pairingID),
                permissionRequestsSupported, { session == token && peerSession == peer }) { input, deadline, done ->
                permissionRequest(input, deadline) { done(it?.permission) }
            }
        }
        publish()
        fun ready() {
            if(token!=session || peer!=peerSession) return
            if (permissionRequestsSupported) finder.sendStart()
            local.androidrelay.companion.helper.HelperRuntime.existing()?.let {
                if (helperSupported) it.peerConnected() else it.connectionChanged()
            }
            requestState()
            offerLock()
        }
        if (supported && permissionRequestsSupported) calibrateDeliveryClock(token,peer,::ready)
        else if(supported) ready()
    }

    fun primaryChanged() = onMain {
        local.androidrelay.companion.relay.RelayPhoneSessions.primaryPairingID?.let(lockWait::connected)
    }

    fun disconnected(token: String, authority: Any? = null) = onMain {
        if (token != session || !owner.accepts(authority)) return@onMain
        retirePending()
        sender = null
        session = ""
        owner.authority = null
        peerSession = ""
        gate.beginSession("")
        state = MacControlUiState(message = UiText.text("Mac 다시 연결 중"), busy = busyActions())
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
            state = confirmedState().withoutOutputInventory()
            send(MacControlCommand(MacControlAction.GET_AUDIO_OUTPUTS))
        }
    }
    fun setAudioOutput(id: String, revision: String) = onMain {
        if (state.audioOutputSupported == true) send(MacControlCommand(MacControlAction.SET_AUDIO_OUTPUT, outputID = id, outputRevision = revision))
    }
    private fun sendFind(id: String, command: MacControlCommand): Boolean {
        val transmit = sender ?: return false
        val valid = MacControlPolicy.normalize(command) ?: return false
        val lifetime = if (valid.action == MacControlAction.FIND_MAC) {
            finder.deliveryLifetime(valid.findToken!!) ?: return false
        } else MacControlPolicy.requestLifetimeMilliseconds(valid.action)
        val deadline = deliveryDeadline(valid.action, lifetime)
        if (valid.action == MacControlAction.FIND_MAC && permissionRequestsSupported && deadline == null) return false
        val ticket = gate.issue(valid.action, affectsState = false)
        return transmit(id, MacControlJson.request(valid, ticket.ordinal, session,
            deadline ?: (System.currentTimeMillis() + lifetime), macClockDeadline = deadline != null))
    }

    private fun publishFind(event: MacFindNotice?) {
        if (event != null) state = state.copy(message = event.text())
        publish()
        MacFindRuntime.update(state.copy(connected = finder.online), event)
    }

    internal fun findScreenState(): MacControlUiState {
        finder.refreshTime()
        return finder.state(state).copy(connected = finder.online)
    }

    internal fun selectFindMac(pairing: String?, restored: MacFindMemory? = null) = onMain {
        finder.select(pairing, restored)
    }

    internal fun findRouteChanged(token: String, authority: Any, available: Boolean) = onMain {
        if (token == session && owner.authority === authority) finder.route(available)
    }

    internal fun findJob() = finder.memory?.job
    internal fun awaitingFindDelivery(token: String) = finder.awaitingDelivery(token)

    fun findMac() = onMain {
        val current = findScreenState()
        if (finder.memory?.job != null) finder.stop()
        else MacFindRuntime.ask(current)
    }

    internal fun confirmFindMac(pairing: String, sound: String?) = onMain { finder.confirm(pairing, sound) }

    fun stopFindingMac() = onMain { finder.stop() }

    internal fun stopFindNotice(pairing: String, token: String) = onMain { finder.stop(pairing, token) }

    internal fun findSound(pairing: String, input: MacFindInput, done: (MacFindReport?) -> Unit) = onMain {
        if (!finder.online || finder.memory?.pairing != pairing || finder.memory?.modern != true ||
            input.operation == MacFindInput.Operation.WATCH || input.startsFind) {
            done(null)
            return@onMain
        }
        typed(MacControlCommand(MacControlAction.FIND_SOUND, findSound = input), { reply ->
            val patch = reply?.takeIf { it.ok && finder.memory?.pairing == pairing }?.state
            if (patch != null) finder.soundUpdated(patch)
            done(patch?.findReport)
        })
    }

    fun lock(pairing: String?) = onMain {
        lockWait.begin(pairing ?: state.pairingID.orEmpty())
        state = state.copy(lockMessage = null)
        updateBusy()
        publish()
        offerLock()
    }

    private fun offerLock() {
        if (state.connected && state.supported && !deliveryClockCalibration && sender != null) lockWait.ready(state.pairingID)
    }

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
        if (finished) drainVolume(finished = true)
        else handler.postDelayed(sendVolume, COALESCE_MILLISECONDS)
    }

    fun setMuted(muted: Boolean) = onMain {
        state = state.copy(muted = muted)
        send(MacControlCommand(MacControlAction.SET_VOLUME, muted = muted))
    }

    fun flushSliders() = onMain {
        observation.clearInteractions()
        handler.removeCallbacks(sendBrightness)
        handler.removeCallbacks(sendVolume)
        sendBrightness.run()
        drainVolume(finished = true)
    }

    fun receive(token: String, replyTo: String?, payload: JSONObject?) {
        if (replyTo == null) return
        if(local.androidrelay.companion.relay.RelayPhoneSessions.receiveAuxiliaryMacControl(token,replyTo,payload)) return
        val decoded = payload?.let { runCatching { MacControlJson.decode(it) }.getOrNull() }
        val cover = decoded?.state?.mediaPlayers?.value?.firstNotNullOfOrNull { it.artwork }
        val bitmap = cover?.let { runCatching { it.decode() }.getOrNull() }
        onMain {
            if (token == session && inputDelivery?.receive(replyTo, decoded) == true) return@onMain
            if (retiringInputs.toList().any { it.first == token && it.second.receive(replyTo, decoded) }) return@onMain
            if (token != session) return@onMain
            if (finder.receive(replyTo, decoded)) return@onMain
            val request = pending.remove(replyTo) ?: return@onMain
            handler.removeCallbacks(request.timeout)
            updateObservation()
            if (request.callback != null) {
                val reply = if (request.ticket.action in MacControlPolicy.QUICK_CONTROLS || request.ticket.action == MacControlAction.DOPP_REMINDERS)
                    payload?.let { runCatching { MacControlJson.decode(it, acknowledgement = true) }.getOrNull() }
                    else decoded?.takeUnless { !state.systemMediaSupported && it.state?.mediaPlayers?.value?.any { p -> p.commands != null } == true }
                if (cover == null) request.callback.invoke(reply)
                else request.callback.invoke(reply?.acceptArtwork(request.artwork, covers, bitmap))
                return@onMain
            }
            if (!gate.accepts(request.ticket, session)) {
                updateBusy()
                return@onMain
            }
            if (request.ticket.action == MacControlAction.LOCK) {
                if (decoded?.error == MacControlRemoteError.STALE && lockWait.waiting) {
                    if (lockWait.stale() && deliveryClock != null) calibrateDeliveryClock(token, peerSession) { offerLock() }
                    updateBusy(); publish(); return@onMain
                }
                lockWait.settled()
            }
            if (request.ticket.action == MacControlAction.GET_STATE && !observation.mayApplySnapshot) {
                updateBusy(); publish(); return@onMain
            }
            if (decoded == null) {
                state = confirmedState().answered(request.ticket.action, UiText.text("Mac 응답 확인 실패"))
                if (request.ticket.action == MacControlAction.GET_STATE) state = state.withoutPermissionState()
                updateBusy()
                publish(request.ticket.action)
                return@onMain
            }
            if (!decoded.ok) {
                if (deliveryClock != null && MacControlPolicy.needsClockSample(request.ticket.action, decoded.error))
                    calibrateDeliveryClock(token, peerSession) { offerLock() }
                state = confirmedState().answered(request.ticket.action, errorMessage(decoded.error, request.ticket.action))
                if (request.ticket.action == MacControlAction.GET_STATE) state = state.withoutPermissionState()
                updateBusy()
                publish(request.ticket.action)
                return@onMain
            }
            if (request.ticket.action == MacControlAction.GET_STATE)
                state = state.withPermissionState(decoded.state)
            decoded.state?.let(::merge)
            state = confirmedState().answered(request.ticket.action, successMessage(request.ticket.action))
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
    fun trackpad(input: MacTrackpadInput, reply: (MacControlReply?) -> Unit) = onMain {
        val delivery = inputDelivery
        if (!state.connected || !state.supported || deliveryClockCalibration || delivery == null) reply(null) else delivery.offer(input, reply)
    }
    internal fun artwork(id: String): Bitmap? = covers[id]

    fun mediaState(size: MacArtworkSize = MacArtworkSize.HOME, reply: (MacControlReply?) -> Unit) = onMain {
        typed(MacControlCommand(MacControlAction.MEDIA_STATE, artwork = covers.request(size, state.mediaArtworkSupported)), reply)
    }

    fun mediaCommand(input: MacMediaInput, size: MacArtworkSize = MacArtworkSize.HOME, reply: (MacControlReply?) -> Unit) = onMain {
        typed(MacControlCommand(MacControlAction.MEDIA_COMMAND, media = input,
            artwork = covers.request(size, state.mediaArtworkSupported)), reply)
    }
    fun companionUpdate(install: Boolean, pairingID: String?, reply: (MacControlReply?) -> Unit) = onMain {
        if (pairingID == null || pairingID != state.pairingID) { reply(null); return@onMain }
        typed(MacControlCommand(if (install) MacControlAction.INSTALL_COMPANION_UPDATE else MacControlAction.CHECK_COMPANION_UPDATE), reply)
    }
    fun notifications(input: MacNotificationInput, reply: (MacControlReply?) -> Unit) = typed(MacControlCommand(MacControlAction.NOTIFICATIONS, notifications = input), reply)
    val quickControlsBlocker: String? get() = when {
        !state.connected || !state.supported || sender == null -> UiText.text("Mac과 연결된 뒤에 다시 눌러 주세요")
        deliveryClockCalibration -> UiText.text("Mac 상태 확인 중")
        !state.quickControlsSupported -> UiText.text("Mac 앱을 업데이트하면 쓸 수 있어요")
        else -> null
    }
    fun quickControlsFailure(reply: MacControlReply?): String? = when {
        reply == null -> UiText.text("Mac이 응답하지 않아요")
        reply.ok -> null
        else -> errorMessage(reply.error, MacControlAction.SEND_CLIPBOARD_TO_PHONE)
    }
    fun pullClipboard(reply: (MacControlReply?) -> Unit) = typed(MacControlCommand(MacControlAction.SEND_CLIPBOARD_TO_PHONE), reply)
    internal fun clipboardHistory(query: ClipboardHistoryQuery, reply: (MacControlReply?) -> Unit) =
        typed(MacControlCommand(MacControlAction.CLIPBOARD_HISTORY, clipboard = query), reply)
    internal fun phoneOff(notice: MacControlCommand, reply: (MacControlReply?) -> Unit) = typed(notice, reply)
    fun enableAllFeatures(failed: (String) -> Unit) {
        val lease = featureEnableLease
        onMain {
            val command = lease?.let { PhoneFeatureEnableGate.command(it, state.pairingID, session, state.connected) }
                ?: return@onMain
            typed(command, { PhoneFeatureEnableGate.failure(it)?.let(failed) })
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
            completed()
        }
    }
    private fun deliveryDeadline(action: MacControlAction, lifetime: Long = MacControlPolicy.requestLifetimeMilliseconds(action)): Long? = deliveryClock?.let { clock ->
        runCatching { clock.deliveryDeadline(SystemClock.elapsedRealtime(), lifetime) }.getOrNull()
    }
    private fun typed(command: MacControlCommand, reply: (MacControlReply?) -> Unit, expiresAtEpochMilliseconds: Long? = null): Unit = onMain {
        if (expiresAtEpochMilliseconds == null && deliveryClockCalibration && command.action != MacControlAction.FIND_SOUND) { reply(null); return@onMain }
        if (MacControlPolicy.normalize(command) == null || !state.connected || !state.supported || sender == null || session.isEmpty() ||
            (command.action in setOf(MacControlAction.MEDIA_STATE, MacControlAction.MEDIA_COMMAND) && !state.mediaSupported) ||
            (command.media != null && command.media.playerID !in MacMediaInput.PLAYERS && !state.systemMediaSupported) ||
            (command.artwork != null && !state.mediaArtworkSupported) ||
            (command.action == MacControlAction.NOTIFICATIONS && !state.notificationsSupported) ||
            (command.action in MacControlPolicy.QUICK_CONTROLS && !state.quickControlsSupported) ||
            (command.action == MacControlAction.DOPP_CHAT && !doppSupported) ||
            (command.action == MacControlAction.CLIPBOARD_HISTORY && !state.clipboardHistorySupported) ||
            (command.action == MacControlAction.DOPP_REMINDERS && !doppRemindersSupported) ||
            (command.action in MacControlPolicy.HELPERS && !helperSupported) ||
            (command.action == MacControlAction.PERMISSION_REQUEST && !permissionRequestsSupported) ||
            (command.action == MacControlAction.ENABLE_ALL_FEATURES && featureEnableLease == null) ||
            !MacTrackpadDeliveryPolicy.mayEnqueue(command.input, pending.values.count { it.callback != null })) { reply(null); return@onMain }
        val id = UUID.randomUUID().toString().lowercase()
        val ticket = gate.issue(command.action, affectsState = false)
        val timeout = Runnable {
            val expired = pending.remove(id) ?: return@Runnable
            updateObservation()
            expired.callback?.invoke(null)
        }
        pending[id] = Pending(ticket, timeout, reply, command.artwork)
        if(command.action !in MacControlPolicy.LONG_INFERENCE_REPLIES) handler.postDelayed(timeout,
            when {
                command.clipboard?.operation == ClipboardHistoryQuery.Operation.TO_PHONE -> 45_000L
                command.action in setOf(MacControlAction.MEDIA_STATE, MacControlAction.MEDIA_COMMAND, MacControlAction.CLIPBOARD_HISTORY) -> 15_000L
                else -> 5_000L
            })
        val wireDeadline=expiresAtEpochMilliseconds ?: deliveryDeadline(command.action)
        if (sender?.invoke(id, MacControlJson.request(command, ticket.ordinal, session, wireDeadline)) != true) {
            pending.remove(id); handler.removeCallbacks(timeout); reply(null)
        }
    }
    private fun send(command: MacControlCommand,
        lifetime: Long = MacControlPolicy.requestLifetimeMilliseconds(command.action),
        id: String = UUID.randomUUID().toString().lowercase()): Boolean {
        val normalized = MacControlPolicy.normalize(command) ?: return false
        if (deliveryClockCalibration) {
            if (normalized.action != MacControlAction.GET_STATE) {
                state = confirmedState().answered(normalized.action, UiText.text("Mac 상태 확인 중"))
                publish(normalized.action)
            }
            return false
        }
        if (!MacControlPolicy.supports(normalized.action, state.audioOutputSupported, state.findMacSupported)) return false
        val activeSender = sender
        if (!state.connected || !state.supported || activeSender == null || session.isEmpty()) {
            state = confirmedState().answered(normalized.action, UiText.text("Mac 연결 필요"))
            publish(normalized.action)
            return false
        }
        val ticket = gate.issue(normalized.action)
        pending.filterValues { it.ticket.action == normalized.action }.keys.toList().forEach { oldID ->
            pending.remove(oldID)?.let { handler.removeCallbacks(it.timeout) }
        }
        val timeout = Runnable {
            val current = pending.remove(id) ?: return@Runnable
            updateObservation()
            if (current.ticket.action == MacControlAction.LOCK) {
                lockWait.missed()
                updateBusy()
                publish()
            } else if (gate.accepts(current.ticket, session)) {
                state = confirmedState().answered(current.ticket.action, UiText.text("Mac 응답 시간 초과"))
                if (current.ticket.action == MacControlAction.GET_STATE) state = state.withoutPermissionState()
                updateBusy()
                publish(current.ticket.action)
            }
        }
        pending[id] = Pending(ticket, timeout)
        handler.postDelayed(timeout, RESPONSE_TIMEOUT_MILLISECONDS)
        state = state.copy(busy = busyActions())
        publish()
        if (!activeSender(id, MacControlJson.request(normalized, ticket.ordinal, session, deliveryDeadline(normalized.action, lifetime)))) {
            pending.remove(id)?.let { handler.removeCallbacks(it.timeout) }
            updateObservation()
            if (normalized.action == MacControlAction.LOCK) return false
            state = confirmedState().answered(normalized.action, UiText.text("요청을 보내지 못했어요. 다시 시도해 주세요."))
            if (normalized.action == MacControlAction.GET_STATE) state = state.withoutPermissionState()
            updateBusy()
            publish(normalized.action)
            return false
        }
        return true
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
        if (patch.volume.present || patch.muted.present) confirmedMuted = patch.muted.value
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
        finder.snapshot(patch)
    }

    private fun confirmedState() = state.copy(
        audioOutputSupported = confirmedAudioOutputSupported,
        audioOutputs = confirmedAudioOutputs,
        selectedOutputID = confirmedSelectedOutputID,
        outputRevision = confirmedOutputRevision,
        lockSupported = confirmedLockSupported,
        brightness = if (observation.blocksField(MacControlAction.SET_BRIGHTNESS)) state.brightness else confirmedBrightness,
        brightnessError = if (observation.blocksField(MacControlAction.SET_BRIGHTNESS)) state.brightnessError else confirmedBrightnessError,
        volume = if (observation.blocksField(MacControlAction.SET_VOLUME)) state.volume else confirmedVolume,
        muted = if (observation.blocksField(MacControlAction.SET_VOLUME)) state.muted else confirmedMuted,
        volumeError = if (observation.blocksField(MacControlAction.SET_VOLUME)) state.volumeError else confirmedVolumeError,
    )

    private fun successMessage(action: MacControlAction): String = when (action) {
        MacControlAction.DOPP_CHAT, MacControlAction.DOPP_REMINDERS, MacControlAction.CLIPBOARD_HISTORY -> state.message
        MacControlAction.HELPER_SYNC, MacControlAction.HELPER_CONTEXT, MacControlAction.HELPER_APPLY,MacControlAction.HELPER_INFERENCE,MacControlAction.HELPER_INFERENCE_RESULT,MacControlAction.HELPER_INFERENCE_CANCEL -> ""
        MacControlAction.GET_STATE -> when {
            confirmedBrightnessError != null && confirmedVolumeError != null -> UiText.text("밝기, 소리 제어 사용 불가")
            confirmedBrightnessError != null -> UiText.text("화면 밝기 사용 불가")
            confirmedVolumeError != null -> UiText.text("소리 제어 사용 불가")
            else -> UiText.text("연결됨")
        }
        MacControlAction.LOCK -> local.androidrelay.companion.product.MacLockPresentation.locked()
        MacControlAction.SET_BRIGHTNESS -> UiText.format("밝기 {0}", percent(confirmedBrightness))
        MacControlAction.SET_VOLUME -> UiText.format("소리 {0}", percent(confirmedVolume))
        MacControlAction.GET_AUDIO_OUTPUTS -> UiText.text("출력 장치 목록을 새로고침했어요")
        MacControlAction.SET_AUDIO_OUTPUT -> UiText.text("Mac 출력 장치를 바꿨어요")
        MacControlAction.FIND_SOUND, MacControlAction.FIND_MAC, MacControlAction.STOP_FIND_MAC -> state.message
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
        MacControlRemoteError.SHARING_OFF -> UiText.text("Mac에서 클립보드 공유 꺼짐")
        MacControlRemoteError.CLIPBOARD_SENDING -> UiText.text("Mac에서 이미지를 받는 중이에요")
        MacControlRemoteError.EXECUTION_FAILED, null -> controlExecutionFailure(action)
    }

    private fun percent(value: Double?): String = value?.let { "${(it * 100).roundToInt()}%" } ?: UiText.text("확인 불가")

    private fun pendingStateActions() = pending.values.mapNotNullTo(mutableSetOf()) {
        if (it.callback == null) it.ticket.action else null
    }

    private fun busyActions(): Set<MacControlAction> = pendingStateActions().apply { if (lockWait.waiting) add(MacControlAction.LOCK) }

    private fun updateBusy() {
        state = state.copy(busy = busyActions())
    }

    private fun retirePending() {
        covers.clear()
        deliveryClock = null
        deliveryClockCalibration = false
        deliveryClockGeneration=Any()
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
        retired.forEach { handler.removeCallbacks(it.timeout); it.callback?.invoke(null) }
        lockWait.disconnected()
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
        finder.route(false)
    }

    private fun updateObservation() {
        observation.update(listeners.isNotEmpty(), state.connected, state.supported,
            pendingStateActions().apply {
                if ((inputDelivery?.pending ?: 0) > 0) add(MacControlAction.TRACKPAD)
            })
    }
    private fun publish(failed: MacControlAction? = null) {
        state = finder.state(state.copy(connectionToken = if (session.isEmpty()) "" else "$session/$peerSession"))
        updateObservation()
        val snapshot = observation.publication(state, failed)
        listeners.toList().forEach { it(snapshot) }
    }

    private fun onMain(action: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) action() else handler.post { action() }
    }
}

internal object MacControlJson {
    fun request(command: MacControlCommand, sequence: Long, session: String, expiresAtEpochMilliseconds: Long? = null,
                nowEpochMilliseconds: Long = System.currentTimeMillis(),
                macClockDeadline: Boolean = expiresAtEpochMilliseconds != null && expiresAtEpochMilliseconds > 0): JSONObject = JSONObject().apply {
        put("format", MacControlPolicy.FORMAT)
        if (macClockDeadline) put("macClockDeadline", true)
        if (command.phoneHold) put("phoneHold", true)
        put("request", JSONObject().apply {
            put("action", command.action.wireValue)
            put("sequence", sequence)
            put("session", session)
            command.value?.let { put("value", it) }
            command.muted?.let { put("muted", it) }
            command.outputID?.let { put("outputID", it) }
            command.outputRevision?.let { put("outputRevision", it) }
            command.findToken?.let { put("findToken", it) }
            command.findSound?.let { put("findSound", it.json()) }
            command.input?.let { input -> put("input", JSONObject().apply {
                put("token", input.token); put("operation", input.operation)
                input.dx?.let { put("dx", it) }; input.dy?.let { put("dy", it) }
                input.button?.let { put("button", it) }; input.down?.let { put("down", it) }; input.phase?.let { put("phase", it) }
            }) }
            command.media?.let { media -> put("media", JSONObject().apply {
                put("playerID", media.playerID); put("revision", media.revision); put("operation", media.operation); media.position?.let { put("position", it) }
            }) }
            command.artwork?.let { put("artwork", it.json()) }
            command.notifications?.let { put("notifications", MacNotificationJson.request(it)) }
            command.dopp?.let { q ->
                put("dopp", JSONObject().apply {
                    q.cursor?.let { put("cursor", it) }
                    q.question?.let { put("question", it) }
                    q.undo?.let { put("undo", it) }
                    q.offset?.let { put("offset", it) }
                })
            }
            command.clipboard?.let { put("clipboard", it.json()) }
            command.helper?.let { put("helper", it.value) }
            command.permission?.let { put("permission", JSONObject(it.toMap())) }
            put("expiresAtEpochMilliseconds", expiresAtEpochMilliseconds ?:
                (nowEpochMilliseconds + MacControlPolicy.requestLifetimeMilliseconds(command.action)))
        })
    }

    fun decode(payload: JSONObject, acknowledgement: Boolean = false): MacControlReply {
        val reply = payload.getJSONObject("reply")
        if (reply.has("dopp")) require(reply.keys().asSequence().toSet() == setOf("ok", "dopp"))
        if (reply.has("clipboard")) require(reply.keys().asSequence().toSet() == setOf("ok", "clipboard"))
        if (reply.has("helper")) require(reply.keys().asSequence().toSet() == setOf("ok", "helper")) { "invalid_helper_reply" }
        val state = if (reply.has("state") && !reply.isNull("state")) {
            val value = reply.getJSONObject("state")
            require(value.keys().asSequence().toSet().all { it in setOf("lockSupported", "brightness", "brightnessError", "volume", "muted", "volumeError",
                "audioOutputSupported", "audioOutputs", "selectedOutputID", "outputRevision", "findMacSupported", "findMacEnabled", "findMacActive", "findMacToken", "findReport", "trackpadSupported", "trackpadError", "mediaPlayers", "macNotifications", "companionUpdateVersion", "accessibilityGranted", "screenRecordingGranted") })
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
                findReport = if (value.has("findReport")) MacFindReport.decode(value.getJSONObject("findReport")) else null,
                findMacActive = permissionBooleanField(value, "findMacActive"), findMacToken = stringField(value, "findMacToken"),
                trackpadSupported = booleanField(value, "trackpadSupported"), trackpadError = errorField(value, "trackpadError"),
                mediaPlayers = if (!value.has("mediaPlayers")) MacControlField() else MacControlField(true,
                    value.getJSONArray("mediaPlayers").let { array ->
                        require(array.length() <= 3)
                        List(array.length()) { mediaPlayer(array.getJSONObject(it)) }
                    }),
            )
        } else null
        return requireNotNull(MacControlReplyParser.parse(MacControlReplyFields(
            format = payload.getString("format"),
            ok = reply.getBoolean("ok"),
            error = if (reply.has("error") && !reply.isNull("error")) reply.getString("error") else null,
            state = state,
            dopp = reply.optJSONObject("dopp")?.let { page ->
                val fragment = if (page.has("fragment")) java.util.Base64.getDecoder()
                    .decode(page.getString("fragment")).also { require(it.isNotEmpty()) } else null
                DoppChatPage(page.getString("cursor"), page.getString("provider"), page.getBoolean("working"),
                    page.optJSONArray("lines")?.let(::doppLines), fragment, page.optBoolean("more"))
            },
            clipboard = reply.optJSONObject("clipboard")?.let(ClipboardHistoryPage::decode),
            helper = reply.optJSONObject("helper")?.let { local.androidrelay.companion.helper.HelperWireReply(it) },
            featureEnable = if (reply.has("featureEnable") && !reply.isNull("featureEnable"))
                PhoneFeatureEnableResult.decode(reply.getJSONObject("featureEnable")) else null,
            permission = if (reply.has("permission") && !reply.isNull("permission"))
                local.androidrelay.companion.permissions.PermissionRequestSnapshot.fromMap(
                    local.androidrelay.companion.protocolv2.V2JSON.parse(reply.getJSONObject("permission").toString().toByteArray())) else null,
        ), acknowledgement)) { "Invalid Mac control reply" }
    }

    private fun mediaPlayer(row: JSONObject): MacMediaPlayer {
        require(row.keys().asSequence().all { it in setOf("id", "name", "revision", "title", "artist", "playing",
            "position", "duration", "error", "commands", "playbackRate", "artwork") })
        val commands = if (row.has("commands")) row.getJSONArray("commands").let { list ->
            require(list.length() <= MacMediaInput.OPERATIONS.size)
            List(list.length()) { list.get(it) as String }
        } else null
        return MacMediaPlayer(row.get("id") as String, row.get("name") as String, stringField(row, "revision").value,
            stringField(row, "title").value, stringField(row, "artist").value, booleanField(row, "playing").value,
            doubleField(row, "position").value, doubleField(row, "duration").value, errorField(row, "error").value,
            commands, if (row.has("playbackRate")) (row.get("playbackRate") as Number).toDouble() else null,
            if (row.has("artwork")) MacMediaArtwork.parse(row.getJSONObject("artwork")) else null)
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
