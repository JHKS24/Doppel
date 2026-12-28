package local.androidrelay.companion.product

data class FindPhoneTimers(val sound: Long = 0, val vibration: Long = 0) {
    fun start(mode: String, now: Long): FindPhoneTimers {
        require(mode in setOf("sound", "vibrate", "both")) { "unsupported" }
        return copy(sound = if (mode != "vibrate") now + 60_000 else sound,
            vibration = if (mode != "sound") now + 60_000 else vibration)
    }
    fun stop(mode: String): FindPhoneTimers {
        require(mode in setOf("sound", "vibrate", "both")) { "unsupported" }
        return copy(sound = if (mode != "vibrate") 0 else sound,
            vibration = if (mode != "sound") 0 else vibration)
    }
    fun expire(now: Long) = copy(sound = sound.takeIf { it > now } ?: 0,
        vibration = vibration.takeIf { it > now } ?: 0)
    internal fun state(inactive: String, playing: () -> Boolean): String = when {
        sound != 0L && !playing() -> "requested"
        sound != 0L || vibration != 0L -> "ringing"
        else -> inactive
    }
    internal fun endedUnheard(next: FindPhoneTimers, heard: () -> Boolean) = sound != 0L && next.sound == 0L && !heard()
    fun next(): Long = listOf(sound, vibration).filter { it > 0 }.minOrNull() ?: 0
}
