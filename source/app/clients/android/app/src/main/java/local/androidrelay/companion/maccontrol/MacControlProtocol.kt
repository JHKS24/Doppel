package local.androidrelay.companion.maccontrol

import local.androidrelay.companion.permissions.*

enum class MacControlAction(val wireValue: String) {
    HELPER_SYNC("helperSync"), HELPER_CONTEXT("helperContext"), HELPER_APPLY("helperApply"), HELPER_INFERENCE("helperInference"), HELPER_INFERENCE_RESULT("helperInferenceResult"), HELPER_INFERENCE_CANCEL("helperInferenceCancel"),
    DOPP_CHAT("doppChat"), DOPP_REMINDERS("doppReminders"), CLIPBOARD_HISTORY("clipboardHistory"),
    GET_STATE("getState"),
    LOCK("lock"),
    SET_BRIGHTNESS("setBrightness"),
    SET_VOLUME("setVolume"),
    GET_AUDIO_OUTPUTS("getAudioOutputs"), SET_AUDIO_OUTPUT("setAudioOutput"),
    FIND_SOUND("findSound"),
    FIND_MAC("findMac"), STOP_FIND_MAC("stopFindMac"), TRACKPAD("trackpad"), MEDIA_STATE("mediaState"), MEDIA_COMMAND("mediaCommand"), NOTIFICATIONS("notifications"), PERMISSION_REQUEST("permissionRequest"), ENABLE_ALL_FEATURES("enableAllFeatures"), CHECK_COMPANION_UPDATE("checkCompanionUpdate"), INSTALL_COMPANION_UPDATE("installCompanionUpdate"),
    SEND_CLIPBOARD_TO_PHONE("sendClipboardToPhone"), PHONE_OFF("phoneOff");

    companion object {
        fun fromWire(value: String): MacControlAction? = entries.firstOrNull { it.wireValue == value }
    }
}

enum class MacControlRemoteError(val wireValue: String) {
    INVALID_REQUEST("invalidRequest"),
    STALE("stale"),
    UNSUPPORTED("unsupported"),
    NO_INTERNAL_DISPLAY("noInternalDisplay"),
    NO_AUDIO_DEVICE("noAudioDevice"),
    PERMISSION_DENIED("permissionDenied"),
    EXECUTION_FAILED("executionFailed"), LEASE_BUSY("leaseBusy"), SECURE_INPUT("secureInput"), LOCKED("locked"),
    CLIPBOARD_EMPTY("clipboardEmpty"), SHARING_OFF("sharingOff"), CLIPBOARD_SENDING("clipboardSending");

    companion object {
        fun fromWire(value: String): MacControlRemoteError? = entries.firstOrNull { it.wireValue == value }
    }
}

data class MacControlCommand(
    val action: MacControlAction,
    val value: Double? = null,
    val muted: Boolean? = null,
    val outputID: String? = null, val outputRevision: String? = null, val findToken: String? = null,
    val input: MacTrackpadInput? = null,
    val media: MacMediaInput? = null,
    val notifications: MacNotificationInput? = null,
    val permission: PermissionRequestInput? = null,
    val helper: local.androidrelay.companion.helper.HelperWireRequest? = null,
    val dopp: DoppChatQuery? = null,
    val clipboard: ClipboardHistoryQuery? = null,
    val findSound: MacFindInput? = null,
    val artwork: MacArtworkRequest? = null,
    val phoneHold: Boolean = false,
)

object MacControlPolicy {
    const val FORMAT = "mac-controls-v1"
    const val REQUEST_LIFETIME_MILLISECONDS = 15_000L
    const val QUICK_CONTROLS_CAPABILITY = "macQuickControlsV1"
    const val PHONE_OFF_MAX_SECONDS = 604_800.0
    val HELPERS = setOf(MacControlAction.HELPER_SYNC, MacControlAction.HELPER_CONTEXT, MacControlAction.HELPER_APPLY,MacControlAction.HELPER_INFERENCE,MacControlAction.HELPER_INFERENCE_RESULT,MacControlAction.HELPER_INFERENCE_CANCEL)
    val LONG_INFERENCE_REPLIES = setOf(MacControlAction.HELPER_INFERENCE,MacControlAction.HELPER_INFERENCE_RESULT)
    val QUICK_CONTROLS = setOf(MacControlAction.SEND_CLIPBOARD_TO_PHONE, MacControlAction.PHONE_OFF)

    fun requestLifetimeMilliseconds(action: MacControlAction): Long = when (action) {
        MacControlAction.TRACKPAD, MacControlAction.MEDIA_COMMAND -> 3_000L
        MacControlAction.HELPER_SYNC, MacControlAction.HELPER_CONTEXT, MacControlAction.HELPER_APPLY,
        MacControlAction.HELPER_INFERENCE, MacControlAction.HELPER_INFERENCE_RESULT, MacControlAction.HELPER_INFERENCE_CANCEL,
        MacControlAction.ENABLE_ALL_FEATURES, MacControlAction.PERMISSION_REQUEST,
        MacControlAction.NOTIFICATIONS, MacControlAction.SEND_CLIPBOARD_TO_PHONE,
        MacControlAction.PHONE_OFF -> 5_000L
        else -> REQUEST_LIFETIME_MILLISECONDS
    }

    internal fun needsClockSample(action: MacControlAction, error: MacControlRemoteError?) =
        error == MacControlRemoteError.STALE && (action == MacControlAction.SET_BRIGHTNESS ||
            action == MacControlAction.SET_VOLUME || action == MacControlAction.GET_STATE)

    fun clampUnit(value: Double): Double? =
        value.takeIf(Double::isFinite)?.coerceIn(0.0, 1.0)

    fun supports(action: MacControlAction, audioOutputs: Boolean?, findMac: Boolean?): Boolean = when (action) {
        MacControlAction.GET_AUDIO_OUTPUTS, MacControlAction.SET_AUDIO_OUTPUT -> audioOutputs == true
        MacControlAction.FIND_MAC, MacControlAction.STOP_FIND_MAC -> findMac == true
        else -> true
    }

    fun normalize(command: MacControlCommand): MacControlCommand? {
        if (command.findSound != null) {
            if (!command.findSound.valid()) return null
            if (command.findSound.startsFind) {
                if (command.action != MacControlAction.FIND_MAC) return null
            } else if (command.action != MacControlAction.FIND_SOUND) return null
        }
        if (command.action != MacControlAction.DOPP_CHAT && command.dopp != null) return null
        if (command.action != MacControlAction.CLIPBOARD_HISTORY && command.clipboard != null) return null
        if (command.action !in HELPERS && command.helper != null) return null
        if (command.action != MacControlAction.TRACKPAD && command.input != null) return null
        if (command.action != MacControlAction.MEDIA_COMMAND && command.media != null) return null
        if (command.artwork != null && (command.action !in setOf(MacControlAction.MEDIA_STATE, MacControlAction.MEDIA_COMMAND) ||
                !command.artwork.valid())) return null
        if (command.action != MacControlAction.NOTIFICATIONS && command.notifications != null) return null
        if (command.action != MacControlAction.PERMISSION_REQUEST && command.permission != null) return null
        if (command.action != MacControlAction.SET_AUDIO_OUTPUT && (command.outputID != null || command.outputRevision != null)) return null
        if (command.action !in setOf(MacControlAction.FIND_MAC, MacControlAction.STOP_FIND_MAC) && command.findToken != null) return null
        return when (command.action) {
            MacControlAction.FIND_SOUND -> command.takeIf { it.value == null && it.muted == null && it.findSound != null }
            MacControlAction.DOPP_CHAT -> command.takeIf { it.value == null && it.muted == null && it.dopp?.valid() == true }
            MacControlAction.CLIPBOARD_HISTORY -> command.takeIf { it.value == null && it.muted == null && it.clipboard?.valid() == true }
            MacControlAction.DOPP_REMINDERS -> command.takeIf { it.value == null && it.muted == null }
            MacControlAction.HELPER_SYNC, MacControlAction.HELPER_CONTEXT, MacControlAction.HELPER_APPLY,MacControlAction.HELPER_INFERENCE,MacControlAction.HELPER_INFERENCE_RESULT,MacControlAction.HELPER_INFERENCE_CANCEL -> command.takeIf { it.value == null && it.muted == null && it.helper != null && it.action.wireValue == "helper" + it.helper.value.getString("kind").replaceFirstChar(Char::uppercaseChar) }
            MacControlAction.PERMISSION_REQUEST -> command.takeIf {
                it.value == null && it.muted == null && it.permission?.valid() == true && !it.permission.category.phone }
            MacControlAction.NOTIFICATIONS -> command.takeIf { it.value == null && it.muted == null && it.notifications?.valid() == true }
            MacControlAction.MEDIA_COMMAND -> command.takeIf { it.value == null && it.muted == null && it.media?.valid() == true }
            MacControlAction.MEDIA_STATE -> command.takeIf { it.value == null && it.muted == null }
            MacControlAction.SEND_CLIPBOARD_TO_PHONE -> command.takeIf { it.value == null && it.muted == null }
            MacControlAction.PHONE_OFF -> command.takeIf {
                val seconds = it.value
                seconds != null && seconds.isFinite() && seconds >= 0 && seconds <= PHONE_OFF_MAX_SECONDS && it.muted == null }
            MacControlAction.TRACKPAD -> command.takeIf { it.value == null && it.muted == null && it.input?.valid() == true }
            MacControlAction.ENABLE_ALL_FEATURES, MacControlAction.CHECK_COMPANION_UPDATE, MacControlAction.INSTALL_COMPANION_UPDATE, MacControlAction.GET_STATE, MacControlAction.GET_AUDIO_OUTPUTS, MacControlAction.LOCK ->
                command.takeIf { it.value == null && it.muted == null }
            MacControlAction.SET_AUDIO_OUTPUT -> command.takeIf {
                it.value == null && it.muted == null && it.outputID?.matches(Regex("[0-9a-f]{32}")) == true &&
                    it.outputRevision?.matches(Regex("[0-9a-f]{64}")) == true }
            MacControlAction.FIND_MAC, MacControlAction.STOP_FIND_MAC -> command.takeIf {
                it.value == null && it.muted == null && it.findToken?.matches(Regex("[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")) == true }
            MacControlAction.SET_BRIGHTNESS -> {
                val value = command.value?.let(::clampUnit)
                command.takeIf { value != null && it.muted == null }?.copy(value = value)
            }
            MacControlAction.SET_VOLUME -> {
                val value = command.value?.let(::clampUnit)
                command.takeIf { (it.value == null || value != null) && (value != null || it.muted != null) }?.copy(value = value)
            }
        }
    }

}

data class MacControlOutputDevice(val id: String, val name: String)

data class MacControlField<T>(val present: Boolean = false, val value: T? = null)

data class MacControlStatePatch(
    val accessibilityGranted: MacControlField<Boolean> = MacControlField(),
    val screenRecordingGranted: MacControlField<Boolean> = MacControlField(),
    val companionUpdateVersion: MacControlField<Long> = MacControlField(),
    val lockSupported: MacControlField<Boolean> = MacControlField(),
    val brightness: MacControlField<Double> = MacControlField(),
    val brightnessError: MacControlField<MacControlRemoteError> = MacControlField(),
    val volume: MacControlField<Double> = MacControlField(),
    val muted: MacControlField<Boolean> = MacControlField(),
    val volumeError: MacControlField<MacControlRemoteError> = MacControlField(),
    val audioOutputSupported: MacControlField<Boolean> = MacControlField(),
    val audioOutputs: MacControlField<List<MacControlOutputDevice>> = MacControlField(),
    val selectedOutputID: MacControlField<String> = MacControlField(),
    val outputRevision: MacControlField<String> = MacControlField(),
    val findMacSupported: MacControlField<Boolean> = MacControlField(),
    val findMacEnabled: MacControlField<Boolean> = MacControlField(),
    val findMacActive: MacControlField<Boolean> = MacControlField(),
    val findMacToken: MacControlField<String> = MacControlField(),
    val findReport: MacFindReport? = null,
    val trackpadSupported: MacControlField<Boolean> = MacControlField(),
    val trackpadError: MacControlField<MacControlRemoteError> = MacControlField(),
    val mediaPlayers: MacControlField<List<MacMediaPlayer>> = MacControlField(),
    val macNotifications: MacControlField<MacNotificationSnapshot> = MacControlField(),
)

data class MacControlReply(
    val ok: Boolean,
    val error: MacControlRemoteError?,
    val state: MacControlStatePatch?,
    val permission: PermissionRequestSnapshot? = null,
    val featureEnable: PhoneFeatureEnableResult? = null,
    val helper: local.androidrelay.companion.helper.HelperWireReply? = null,
    val dopp: DoppChatPage? = null,
    val clipboard: ClipboardHistoryPage? = null,
)

data class MacControlReplyFields(
    val format: String,
    val ok: Boolean,
    val error: String?,
    val state: MacControlStatePatch?,
    val permission: PermissionRequestSnapshot? = null,
    val featureEnable: PhoneFeatureEnableResult? = null,
    val helper: local.androidrelay.companion.helper.HelperWireReply? = null,
    val dopp: DoppChatPage? = null,
    val clipboard: ClipboardHistoryPage? = null,
)

object MacControlReplyParser {
    fun parse(fields: MacControlReplyFields, acknowledgement: Boolean = false): MacControlReply? {
        if (fields.format != MacControlPolicy.FORMAT) return null
        val error = fields.error?.let(MacControlRemoteError::fromWire) ?: if (fields.error == null) null else return null
        if (fields.ok == (error != null)) return null
        if (fields.clipboard != null) return if (fields.ok && fields.state == null && fields.permission == null && fields.dopp == null &&
            fields.featureEnable == null && fields.helper == null && fields.clipboard.valid()) MacControlReply(true, null, null, clipboard = fields.clipboard) else null
        if (fields.dopp != null) return if (fields.ok && fields.state == null && fields.permission == null &&
            fields.featureEnable == null && fields.helper == null) MacControlReply(true, null, null, dopp = fields.dopp) else null
        if (fields.helper != null) return if (fields.ok && fields.state == null && fields.permission == null && fields.featureEnable == null) MacControlReply(true, null, null, helper = fields.helper) else null
        if (acknowledgement) return if ((fields.state == null || !reports(fields.state)) && fields.permission == null && fields.featureEnable == null)
            MacControlReply(fields.ok, error, null) else null
        if (fields.featureEnable != null) return if (fields.ok && fields.state == null && fields.permission == null && fields.featureEnable.valid())
            MacControlReply(true, null, null, featureEnable = fields.featureEnable) else null
        if (fields.permission != null) return if (fields.ok && fields.state == null && !fields.permission.category.phone)
            MacControlReply(true, null, null, fields.permission) else null
        val state = if (fields.state == null) null else bounded(fields.state) ?: return null
        if (fields.ok && (state == null || !reports(state))) return null
        return MacControlReply(fields.ok, error, state)
    }

    private fun reports(state: MacControlStatePatch) = state.accessibilityGranted.present || state.screenRecordingGranted.present || state.lockSupported.present || state.brightness.present ||
        state.brightnessError.present || state.volume.present || state.muted.present || state.volumeError.present ||
        state.audioOutputSupported.present || state.audioOutputs.present || state.selectedOutputID.present || state.outputRevision.present || state.findMacSupported.present || state.findMacEnabled.present || state.findMacActive.present || state.findMacToken.present || state.trackpadSupported.present || state.trackpadError.present || state.mediaPlayers.present || state.macNotifications.present || state.companionUpdateVersion.present

    private fun bounded(value: MacControlStatePatch): MacControlStatePatch? {
        if (value.accessibilityGranted.present && value.accessibilityGranted.value == null) return null
        if (value.screenRecordingGranted.present && value.screenRecordingGranted.value == null) return null
        if (value.macNotifications.present && value.macNotifications.value?.valid() != true) return null
        if (value.mediaPlayers.present && (value.mediaPlayers.value == null || value.mediaPlayers.value.size > 3 ||
                value.mediaPlayers.value.count { it.commands != null } > 1 ||
                value.mediaPlayers.value.count { it.artwork != null } > 1 ||
                value.mediaPlayers.value.any { !it.valid() } || value.mediaPlayers.value.map { it.id }.toSet().size != value.mediaPlayers.value.size)) return null
        val brightness = bounded(value.brightness) ?: return null
        val volume = bounded(value.volume) ?: return null
        val outputs = value.audioOutputs.value
        if (value.audioOutputs.present && (outputs == null || outputs.map { it.id }.toSet().size != outputs.size ||
                outputs.any { !it.id.matches(Regex("[0-9a-f]{32}")) || it.name.isEmpty() || it.name.toByteArray(Charsets.UTF_8).size > 96 })) return null
        if (value.selectedOutputID.present && value.selectedOutputID.value?.matches(Regex("[0-9a-f]{32}")) != true) return null
        if (outputs != null && value.selectedOutputID.value != null && outputs.none { it.id == value.selectedOutputID.value }) return null
        if (value.outputRevision.present && value.outputRevision.value?.matches(Regex("[0-9a-f]{64}")) != true) return null
        if (value.findReport?.valid(value.findMacActive.value, value.findMacToken.value) == false) return null
        if (value.findMacToken.present && value.findMacToken.value?.matches(Regex("[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")) != true) return null
        if (value.findMacActive.value == true && value.findMacToken.value == null) return null
        if (value.findMacToken.value != null && value.findMacActive.value != true) return null
        return value.copy(brightness = brightness, volume = volume)
    }

    private fun bounded(field: MacControlField<Double>): MacControlField<Double>? {
        if (!field.present) return field
        val value = field.value ?: return null
        return MacControlField(true, MacControlPolicy.clampUnit(value) ?: return null)
    }
}

data class MacControlTicket(
    val session: String,
    val action: MacControlAction,
    val ordinal: Long,
)

class MacControlReplyGate {
    private var session = ""
    private var ordinal = 0L
    private val latest = mutableMapOf<MacControlAction, Long>()

    fun beginSession(value: String) {
        session = value
        ordinal = 0
        latest.clear()
    }

    fun issue(action: MacControlAction, affectsState: Boolean = true): MacControlTicket {
        ordinal += 1
        if (affectsState) latest[family(action)] = ordinal
        return MacControlTicket(session, action, ordinal)
    }

    fun accepts(ticket: MacControlTicket, activeSession: String): Boolean =
        ticket.session == session &&
            activeSession == session &&
            latest[family(ticket.action)] == ticket.ordinal &&
            (ticket.action != MacControlAction.GET_STATE || latest.values.none { it > ticket.ordinal }) &&
            (ticket.action != MacControlAction.GET_AUDIO_OUTPUTS || (latest[MacControlAction.SET_AUDIO_OUTPUT] ?: Long.MIN_VALUE) <= ticket.ordinal) &&
            (ticket.action == MacControlAction.GET_STATE ||
                (latest[MacControlAction.GET_STATE] ?: Long.MIN_VALUE) <= ticket.ordinal)
    private fun family(action: MacControlAction) = if (action == MacControlAction.STOP_FIND_MAC) MacControlAction.FIND_MAC else action
}

class MacControlValueCoalescer {
    private val values = mutableMapOf<MacControlAction, Double>()
    private var lastVolume: Double? = null

    fun stage(action: MacControlAction, value: Double): Double? {
        if (action !in setOf(MacControlAction.SET_BRIGHTNESS, MacControlAction.SET_VOLUME)) return null
        val bounded = MacControlPolicy.clampUnit(value) ?: return null
        values[action] = bounded
        return bounded
    }

    fun drain(action: MacControlAction): Double? = values.remove(action)
    fun drainVolume(finished: Boolean): Double? {
        val value = drain(MacControlAction.SET_VOLUME)
        if (!finished && value == lastVolume) return null
        lastVolume = if (finished) null else value
        return value
    }
    fun clear() { values.clear(); lastVolume = null }
}
