package local.androidrelay.companion.product

internal enum class PhoneControlCommand(val wire: String) {
    BACK("back"), HOME("home"), RECENTS("recents"), WAKE("screenWake"), SLEEP("screenSleep"),
    VOLUME_DOWN("volumeDown"), VOLUME_UP("volumeUp"), VOLUME_MUTE("volumeMute"),
    BRIGHTNESS_DOWN("brightnessDown"), BRIGHTNESS_UP("brightnessUp"), BRIGHTNESS_MANUAL("brightnessManual"),
    ROTATE("rotate"), ROTATION_GUARD("rotationGuard"), FORWARD("forward");
    val requiresScreen: Boolean get() = this !in setOf(VOLUME_DOWN, VOLUME_UP, VOLUME_MUTE)
    companion object {
        fun decode(parameters: Map<String, Any?>): PhoneControlCommand {
            require(parameters.keys == setOf("command")) { "invalid" }
            return entries.firstOrNull { it.wire == parameters["command"] } ?: error("invalid")
        }
    }
}
internal enum class PhoneControlAvailability(val wire: String) {
    AVAILABLE("available"), PERMISSION("permissionRequired"), UNSUPPORTED("unsupported"), LOCKED("locked"), FAILED("failed");
    fun requireAvailable() = check(this == AVAILABLE) {
        when (this) { PERMISSION, LOCKED -> "permission"; UNSUPPORTED -> "unsupported_operation"; else -> "unavailable" }
    }
}
internal data class PhoneControlSnapshot(
    val interactive: Boolean? = null, val locked: Boolean = true,
    val accessibility: Boolean = false, val actions: Set<PhoneControlCommand> = emptySet(),
    val canWake: Boolean = false, val mediaReady: Boolean = false, val canWrite: Boolean = false,
    val brightnessMode: String = "unknown", val brightness: Int? = null,
    val volume: Int? = null, val volumeMax: Int? = null, val muted: Boolean? = null,
    val rotation: Int? = null, val rotationGuard: Boolean? = null,
    val unlockDisplayWidth: Int? = null, val unlockDisplayHeight: Int? = null,
    val keyguardKnown: Boolean = true, val accidentalTouchProtection: Boolean? = null,
    val accidentalTouchProtectionSupported: Boolean? = null,
    val keyboardLanguageTag: String? = null, val keyboardHasKorean: Boolean? = null,
    val volumeMin: Int? = null, val volumeFixed: Boolean = false,
    val mediaOutputs: List<PhoneMediaOutputDevice>? = null,
) {
    fun availability(command: PhoneControlCommand): PhoneControlAvailability = when (command) {
        PhoneControlCommand.FORWARD -> PhoneControlAvailability.UNSUPPORTED
        PhoneControlCommand.BACK, PhoneControlCommand.HOME, PhoneControlCommand.RECENTS, PhoneControlCommand.SLEEP -> when {
            !accessibility -> PhoneControlAvailability.PERMISSION
            command == PhoneControlCommand.RECENTS && locked -> PhoneControlAvailability.LOCKED
            command !in actions -> PhoneControlAvailability.UNSUPPORTED
            else -> PhoneControlAvailability.AVAILABLE
        }
        PhoneControlCommand.WAKE -> if (canWake) PhoneControlAvailability.AVAILABLE else PhoneControlAvailability.PERMISSION
        PhoneControlCommand.VOLUME_DOWN, PhoneControlCommand.VOLUME_UP, PhoneControlCommand.VOLUME_MUTE ->
            if (volumeFixed) PhoneControlAvailability.UNSUPPORTED
            else if (mediaReady) PhoneControlAvailability.AVAILABLE else PhoneControlAvailability.FAILED
        PhoneControlCommand.BRIGHTNESS_MANUAL -> if (canWrite) PhoneControlAvailability.AVAILABLE else PhoneControlAvailability.PERMISSION
        PhoneControlCommand.BRIGHTNESS_DOWN, PhoneControlCommand.BRIGHTNESS_UP -> when {
            brightnessMode == "automatic" -> PhoneControlAvailability.UNSUPPORTED
            !canWrite -> PhoneControlAvailability.PERMISSION
            brightnessMode != "manual" || brightness == null -> PhoneControlAvailability.FAILED
            else -> PhoneControlAvailability.AVAILABLE
        }
        PhoneControlCommand.ROTATE, PhoneControlCommand.ROTATION_GUARD -> when {
            !canWrite -> PhoneControlAvailability.PERMISSION
            rotation == null || rotationGuard == null -> PhoneControlAvailability.FAILED
            else -> PhoneControlAvailability.AVAILABLE
        }
    }
    fun wire(): Map<String, Any?> = mapOf(
        "availability" to PhoneControlCommand.entries.associate { it.wire to availability(it).wire },
        "keyboardLanguageTag" to keyboardLanguageTag, "keyboardHasKorean" to keyboardHasKorean,
        "brightnessMode" to brightnessMode, "interactive" to interactive,
        "keyguardLocked" to locked.takeIf { keyguardKnown },
        "unlockDisplayWidth" to unlockDisplayWidth, "unlockDisplayHeight" to unlockDisplayHeight,
        "unlockReadbackCapabilities" to listOf(local.androidrelay.companion.guard.AccidentalTouchProtection.CAPABILITY),
        "accidentalTouchProtection" to accidentalTouchProtection,
        "accidentalTouchProtectionSupported" to accidentalTouchProtectionSupported,
        "brightness" to brightness, "volume" to volume, "volumeMin" to volumeMin, "volumeMax" to volumeMax,
        "mediaOutputs" to mediaOutputs?.map { it.wire() },
        "mediaRouting" to "systemPickerRequired",
        "muted" to muted, "rotation" to rotation, "rotationGuard" to rotationGuard)
}

internal data class PhoneMediaOutputDevice(val id: String, val name: String, val kind: String) {
    fun wire(): Map<String, String> = mapOf("id" to id, "name" to name, "kind" to kind)
}

internal sealed interface PhoneControlOperation {
    data class Global(val command: PhoneControlCommand) : PhoneControlOperation
    data object Wake : PhoneControlOperation
    data class Volume(val command: PhoneControlCommand) : PhoneControlOperation
    data object ManualBrightness : PhoneControlOperation
    data class Brightness(val value: Int) : PhoneControlOperation
    data class Rotation(val value: Int) : PhoneControlOperation
    data class RotationGuard(val locked: Boolean) : PhoneControlOperation
}
internal object PhoneControlPolicy {
    fun plan(command: PhoneControlCommand, state: PhoneControlSnapshot): PhoneControlOperation {
        state.availability(command).requireAvailable()
        return when (command) {
            PhoneControlCommand.BACK, PhoneControlCommand.HOME, PhoneControlCommand.RECENTS, PhoneControlCommand.SLEEP -> PhoneControlOperation.Global(command)
            PhoneControlCommand.WAKE -> PhoneControlOperation.Wake
            PhoneControlCommand.VOLUME_DOWN, PhoneControlCommand.VOLUME_UP, PhoneControlCommand.VOLUME_MUTE -> PhoneControlOperation.Volume(command)
            PhoneControlCommand.BRIGHTNESS_MANUAL -> PhoneControlOperation.ManualBrightness
            PhoneControlCommand.BRIGHTNESS_DOWN, PhoneControlCommand.BRIGHTNESS_UP -> PhoneControlOperation.Brightness(
                (checkNotNull(state.brightness) + if (command == PhoneControlCommand.BRIGHTNESS_UP) 25 else -25).coerceIn(1, 255))
            PhoneControlCommand.ROTATE -> PhoneControlOperation.Rotation((checkNotNull(state.rotation) + 1) % 4)
            PhoneControlCommand.ROTATION_GUARD -> PhoneControlOperation.RotationGuard(state.rotationGuard != true)
            PhoneControlCommand.FORWARD -> error("unsupported_operation")
        }
    }
}
