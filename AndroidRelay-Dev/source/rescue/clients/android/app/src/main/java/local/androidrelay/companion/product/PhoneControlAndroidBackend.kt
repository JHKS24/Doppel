package local.androidrelay.companion.product

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.display.DisplayManager
import android.media.AudioManager
import android.media.AudioDeviceInfo
import android.os.PowerManager
import android.provider.Settings
import android.view.Display
import local.androidrelay.companion.guard.GuardClient

internal class PhoneControlAndroidBackend(private val context: Context) : PhoneControlBackend {
    @Suppress("DEPRECATION")
    override fun observe(): PhoneControlSnapshot {
        val guard = runCatching { GuardClient.call(context, "phoneControlState") }.getOrNull()
        val audio = context.getSystemService(AudioManager::class.java)
        val power = context.getSystemService(PowerManager::class.java)
        fun setting(key: String) = runCatching { Settings.System.getInt(context.contentResolver, key) }.getOrNull()
        val brightnessMode = when (setting(Settings.System.SCREEN_BRIGHTNESS_MODE)) {
            Settings.System.SCREEN_BRIGHTNESS_MODE_MANUAL -> "manual"
            Settings.System.SCREEN_BRIGHTNESS_MODE_AUTOMATIC -> "automatic"
            else -> "unknown"
        }
        val display = runCatching { context.getSystemService(DisplayManager::class.java)?.getDisplay(Display.DEFAULT_DISPLAY) }.getOrNull()
        val rotation = runCatching { display?.rotation }.getOrNull()
        val unlockSize = runCatching { display?.let { android.graphics.Point().also(it::getRealSize) } }.getOrNull()
            ?.takeIf { it.x in 2..8192 && it.y in 2..8192 }
        val volume = runCatching { audio?.getStreamVolume(AudioManager.STREAM_MUSIC) }.getOrNull()
        val maximum = runCatching { audio?.getStreamMaxVolume(AudioManager.STREAM_MUSIC) }.getOrNull()
        val minimum = runCatching { audio?.getStreamMinVolume(AudioManager.STREAM_MUSIC) }.getOrNull()
        val mute = runCatching { audio?.isStreamMute(AudioManager.STREAM_MUSIC) }.getOrNull()
        val outputs = runCatching {
            audio?.getDevices(AudioManager.GET_DEVICES_OUTPUTS)?.filter {
                it.type !in setOf(AudioDeviceInfo.TYPE_BUILTIN_EARPIECE, AudioDeviceInfo.TYPE_TELEPHONY)
            }?.map {
                PhoneMediaOutputDevice(it.id.toString(),
                    if (it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER) "Phone speaker" else it.productName.toString(),
                    if (it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER) "speaker" else "external")
            }
        }.getOrNull()
        val actions = guard?.optJSONArray("actions")
        val keyboard = PhoneKeyboardLanguage.observe(context)
        return PhoneControlSnapshot(
            keyboardLanguageTag = keyboard.languageTag, keyboardHasKorean = keyboard.hasKorean,
            interactive = power?.isInteractive, locked = guard?.optBoolean("locked", true) ?: true,
            keyguardKnown = guard?.has("locked") == true,
            unlockDisplayWidth = unlockSize?.x, unlockDisplayHeight = unlockSize?.y,
            accidentalTouchProtectionSupported = local.androidrelay.companion.guard.AccidentalTouchProtection.supported(android.os.Build.MANUFACTURER),
            accidentalTouchProtection = guard?.takeIf { it.has("accidentalTouchProtection") && !it.isNull("accidentalTouchProtection") }
                ?.optBoolean("accidentalTouchProtection"),
            accessibility = guard?.optBoolean("accessibility", false) == true,
            actions = PhoneControlCommand.entries.filter { command ->
                actions != null && (0 until actions.length()).any { actions.optString(it) == command.wire }
            }.toSet(),
            canWake = power != null && context.checkSelfPermission(Manifest.permission.WAKE_LOCK) == PackageManager.PERMISSION_GRANTED,
            mediaReady = audio != null && volume != null && maximum != null && mute != null,
            canWrite = Settings.System.canWrite(context), brightnessMode = brightnessMode,
            brightness = setting(Settings.System.SCREEN_BRIGHTNESS)?.takeIf { it in 0..255 },
            volume = volume, volumeMax = maximum, muted = mute, rotation = rotation?.takeIf { it in 0..3 },
            volumeMin = minimum, volumeFixed = audio?.isVolumeFixed == true, mediaOutputs = outputs,
            rotationGuard = setting(Settings.System.ACCELEROMETER_ROTATION)?.takeIf { it in 0..1 }?.let { it == 0 })
    }
    override fun apply(operation: PhoneControlOperation) {
        when (operation) {
            is PhoneControlOperation.Global -> GuardClient.call(context, "phoneControl", operation.command.wire)
            PhoneControlOperation.Wake -> wake()
            is PhoneControlOperation.Volume -> {
                val audio = checkNotNull(context.getSystemService(AudioManager::class.java)) { "unavailable" }
                check(!audio.isVolumeFixed) { "unsupported_operation" }
                val direction = when (operation.command) {
                    PhoneControlCommand.VOLUME_DOWN -> AudioManager.ADJUST_LOWER
                    PhoneControlCommand.VOLUME_UP -> AudioManager.ADJUST_RAISE
                    PhoneControlCommand.VOLUME_MUTE -> AudioManager.ADJUST_TOGGLE_MUTE
                    else -> error("invalid")
                }
                audio.adjustStreamVolume(AudioManager.STREAM_MUSIC, direction, 0)
            }
            PhoneControlOperation.ManualBrightness -> {
                requireWriteSettings()
                put(Settings.System.SCREEN_BRIGHTNESS_MODE, Settings.System.SCREEN_BRIGHTNESS_MODE_MANUAL)
            }
            is PhoneControlOperation.Brightness -> {
                requireWriteSettings()
                check(Settings.System.getInt(context.contentResolver, Settings.System.SCREEN_BRIGHTNESS_MODE) == Settings.System.SCREEN_BRIGHTNESS_MODE_MANUAL) { "unsupported_operation" }
                put(Settings.System.SCREEN_BRIGHTNESS, operation.value)
            }
            is PhoneControlOperation.Rotation -> {
                requireWriteSettings()
                put(Settings.System.USER_ROTATION, operation.value)
                put(Settings.System.ACCELEROMETER_ROTATION, 0)
            }
            is PhoneControlOperation.RotationGuard -> {
                requireWriteSettings()
                if (operation.locked) {
                    val rotation = checkNotNull(observe().rotation) { "unavailable" }
                    put(Settings.System.USER_ROTATION, rotation)
                }
                put(Settings.System.ACCELEROMETER_ROTATION, if (operation.locked) 0 else 1)
            }
        }
    }
    private fun requireWriteSettings() = check(Settings.System.canWrite(context)) { "permission" }
    private fun put(key: String, value: Int) = check(Settings.System.putInt(context.contentResolver, key, value)) { "unavailable" }
    @SuppressLint("WakelockTimeout")
    @Suppress("DEPRECATION")
    private fun wake() {
        check(context.checkSelfPermission(Manifest.permission.WAKE_LOCK) == PackageManager.PERMISSION_GRANTED) { "permission" }
        val power = checkNotNull(context.getSystemService(PowerManager::class.java)) { "unavailable" }
        if (power.isInteractive) return
        val lock = power.newWakeLock(PowerManager.SCREEN_BRIGHT_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP,
            "AndroidRelay:phoneControlWake")
        try { lock.acquire(1000) } finally { if (lock.isHeld) lock.release() }
    }
}
