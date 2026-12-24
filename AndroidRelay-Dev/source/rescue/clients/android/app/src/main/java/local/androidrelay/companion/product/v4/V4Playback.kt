package local.androidrelay.companion.product.v4

import local.androidrelay.companion.UiText
import local.androidrelay.companion.maccontrol.MacControlRemoteError
import local.androidrelay.companion.maccontrol.MacMediaInput
import local.androidrelay.companion.maccontrol.MacMediaPlayer
import local.androidrelay.companion.product.ProductAccent
import local.androidrelay.companion.product.ProductPlayerLook
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

internal enum class V4PlayerKey {
    BACK, PREVIOUS, PLAY, NEXT, AHEAD;

    companion object {
        fun of(player: MacMediaPlayer?): List<V4PlayerKey> {
            if (player == null || player.error != null) return emptyList()
            val play = player.supports(if (player.playing == true) "pause" else "play")
            if (V4Songs.idle(player)) return if (play) listOf(PLAY) else emptyList()
            val timed = player.supports("seek")
            return entries.filter {
                when (it) {
                    BACK, AHEAD -> timed
                    PREVIOUS -> player.supports("previous")
                    PLAY -> play
                    NEXT -> player.supports("next")
                }
            }
        }
    }
}

internal object V4Songs {
    fun idle(player: MacMediaPlayer) = player.error == null && player.commands == null && player.title.isNullOrBlank()

    fun choices(players: List<MacMediaPlayer>) =
        players.filter { it.error != MacControlRemoteError.UNSUPPORTED }

    fun previous(player: MacMediaPlayer, at: Double) = if (at > RESTART && player.supports("seek")) "seek" else "previous"

    private const val RESTART = 3.0
}

internal class V4Jump {
    var total = 0
        private set

    fun press(seconds: Int): Int {
        total += seconds
        return total
    }

    fun rest() { total = 0 }

    companion object {
        const val STEP = 10
        const val SPOKEN_STEP = 5
        const val SEND_MS = 250L
        const val SHOWN_MS = 750L

        fun land(at: Double, seconds: Int, length: Double) = (at + seconds).coerceIn(0.0, max(0.0, length - 1))

        fun words(total: Int): String = when {
            total > 0 -> UiText.format("{0}초 앞으로", total)
            total < 0 -> UiText.format("{0}초 뒤로", -total)
            else -> UiText.text("처음 자리")
        }
    }
}

internal object V4PlayerPull {
    const val TOUCHED = 7f
    private const val FAST = .45f
    private const val FAR = .22f
    private const val UPWARD = -.2f
    private const val STIFF = .12f
    private const val TURN_FAST = .4f
    private const val TURN_FAR = 90f

    fun follow(from: Float, moved: Float, room: Float) = (from - (if (moved < 0) moved * STIFF else moved) / room).coerceIn(0f, 1f)

    fun closes(open: Float, speed: Float) = speed > FAST || open < 1f - FAR && speed > UPWARD

    fun turns(moved: Float, speed: Float) = when {
        moved < -TURN_FAR || speed < -TURN_FAST -> 1
        moved > TURN_FAR || speed > TURN_FAST -> -1
        else -> 0
    }
}

internal class V4PlayerSpring {
    var at = 0f
        private set
    var speed = 0f
        private set
    var goal = 0f
        private set
    val still get() = at == goal && speed == 0f

    fun aim(to: Float, push: Float = speed) {
        goal = to
        speed = push
    }

    fun hold(to: Float) {
        at = to
        speed = 0f
    }

    fun rest(to: Float) {
        hold(to)
        goal = to
    }

    fun step(seconds: Float) {
        val pull = if (goal > 0f) OPENING else CLOSING
        val far = at - goal
        val push = speed + pull * far
        val fade = exp(-pull * seconds)
        at = goal + (far + push * seconds) * fade
        speed = (speed - pull * push * seconds) * fade
        if (abs(at - goal) < NEAR && abs(speed) < SLOW) rest(goal)
    }

    private companion object {
        const val OPENING = 13.5f
        const val CLOSING = 15f
        const val NEAR = .0015f
        const val SLOW = .02f
    }
}

internal data class V4CoverSize(val wide: Float, val tall: Float) {
    val film get() = wide > tall

    companion object {
        const val FULL = 318f
        private const val SMALL = 200f
        private const val FILM = 342f
        private const val SHARP = 300
        private const val LONG = 1.3f
        private const val SCREEN = 16f / 9f

        fun of(width: Int, height: Int, room: Float, coming: Boolean = false): V4CoverSize {
            if (width <= 0 || height <= 0) return V4CoverSize(room, room)
            val small = min(room, SMALL)
            val sharp = coming || max(width, height) >= SHARP
            if (width < height * LONG) return if (sharp) V4CoverSize(room, room) else V4CoverSize(small, small)
            val wide = if (sharp) room * FILM / FULL else small
            return V4CoverSize(wide, wide / SCREEN)
        }
    }
}

internal class V4Tint(private val look: ProductPlayerLook) {
    fun of(average: Int): Int {
        val red = average shr 16 and 0xFF
        val green = average shr 8 and 0xFF
        val blue = average and 0xFF
        val high = max(red, max(green, blue))
        val low = min(red, min(green, blue))
        if (high == 0) return look.ground
        val pale = high * (1 - if (look.dark) CALM else PASTEL * min(1f, high / DIM))
        val calm = if (high == low || low >= pale) 1f else (high - pale) / (high - low)
        val lift = if (look.dark) 1f else BRIGHT / high
        var share = 1f
        fun part(value: Int, shift: Int): Float {
            val floor = if (look.dark) 0 else look.ground shr shift and 0xFF
            return floor + ((high - (high - value) * calm) * lift - floor) * share
        }
        while (share > 0f) {
            val tint = opaque(part(red, 16), part(green, 8), part(blue, 0))
            if (ProductAccent.contrast(look.words, on(tint)) >= READS) return tint
            share -= .05f
        }
        return look.ground
    }

    fun on(tint: Int) = ProductAccent.blend(look.ground, tint, if (look.dark) STRONG else FAINT)

    companion object {
        private const val STRONG = .62f
        private const val FAINT = .34f
        private const val CALM = .6f
        private const val PASTEL = .5f
        private const val BRIGHT = 240f
        private const val DIM = 96f
        private const val READS = 4.6
        private const val GREY = 8

        fun average(pixels: IntArray): Int {
            var red = 0
            var green = 0
            var blue = 0
            var all = 0
            for (pixel in pixels) {
                val r = pixel shr 16 and 0xFF
                val g = pixel shr 8 and 0xFF
                val b = pixel and 0xFF
                val weight = GREY + max(r, max(g, b)) - min(r, min(g, b))
                red += r * weight
                green += g * weight
                blue += b * weight
                all += weight
            }
            val count = all.coerceAtLeast(1).toFloat()
            return opaque(red / count, green / count, blue / count)
        }

        private fun opaque(red: Float, green: Float, blue: Float) =
            0xFF shl 24 or (red.roundToInt() shl 16) or (green.roundToInt() shl 8) or blue.roundToInt()
    }
}

internal enum class V4OutputLook(val glyph: String) {
    LAPTOP("laptop"), COMPUTER("computer"), EARS("earphones"), SPEAKER("output");

    companion object {
        private val ears = listOf("airpods", "buds", "headphone", "earphone", "headset", "beats", "이어폰", "헤드폰", "헤드셋", "버즈")
        private val computers = listOf("imac", "mac mini", "mac studio", "mac pro", "display", "디스플레이")

        fun of(name: String): V4OutputLook {
            val plain = name.lowercase()
            return when {
                ears.any(plain::contains) -> EARS
                "macbook" in plain -> LAPTOP
                computers.any(plain::contains) -> COMPUTER
                else -> SPEAKER
            }
        }
    }
}

internal object V4AppMark {
    fun letter(player: MacMediaPlayer?): String? {
        val name = player?.name?.trim().orEmpty()
        if (name.isEmpty() || player?.id in MacMediaInput.PLAYERS) return null
        return name.substring(0, name.offsetByCodePoints(0, 1)).uppercase()
    }
}
