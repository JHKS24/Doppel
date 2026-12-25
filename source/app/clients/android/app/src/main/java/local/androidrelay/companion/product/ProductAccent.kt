package local.androidrelay.companion.product

import android.content.Context
import android.content.SharedPreferences
import android.graphics.Color
import kotlin.math.pow
import kotlin.math.roundToInt

internal enum class AccentPreset(val code: String, val label: String, val fill: Int, private val linkDark: Int, private val linkLight: Int) {
    BLUE("blue", "파랑", 0xFF376FDE.toInt(), 0xFF8FB4FF.toInt(), 0xFF1F57C8.toInt()),
    GREEN("green", "초록", 0xFF2B7A4B.toInt(), 0xFF83CFA0.toInt(), 0xFF21633C.toInt()),
    TEAL("teal", "청록", 0xFF1F7782.toInt(), 0xFF7CCBD6.toInt(), 0xFF175F68.toInt()),
    ORANGE("orange", "주황", 0xFFB0561B.toInt(), 0xFFF0AA7C.toInt(), 0xFF8F4312.toInt()),
    RED("red", "빨강", 0xFFBE403B.toInt(), 0xFFF29C96.toInt(), 0xFFA1302C.toInt()),
    PINK("pink", "분홍", 0xFFB54678.toInt(), 0xFFF0A3C6.toInt(), 0xFF963460.toInt()),
    PURPLE("purple", "보라", 0xFF7056C2.toInt(), 0xFFBDA9FF.toInt(), 0xFF5940A8.toInt()),
    GRAPHITE("graphite", "회색", 0xFF626875.toInt(), 0xFFBBC0CB.toInt(), 0xFF4C515C.toInt());

    fun link(dark: Boolean) = if (dark) linkDark else linkLight

    companion object {
        val default = BLUE
        fun parse(code: String?): AccentPreset = entries.firstOrNull { it.code == code } ?: default
    }
}

internal object ProductAccent {
    private const val KEY = "accent"
    const val ON_FILL = Color.WHITE

    fun current(settings: ProductSettings): AccentPreset = current(settings.prefs)

    fun current(prefs: SharedPreferences): AccentPreset = AccentPreset.parse(prefs.getString(KEY, null))

    fun current(context: Context): AccentPreset = current(context.getSharedPreferences("product.v1", Context.MODE_PRIVATE))

    fun set(settings: ProductSettings, preset: AccentPreset) = set(settings.prefs, preset)

    fun set(prefs: SharedPreferences, preset: AccentPreset) {
        prefs.edit().putString(KEY, preset.code).apply()
    }

    fun pick(surface: Int, preset: AccentPreset, dark: Boolean): Int = blend(surface, preset.fill, if (dark) .24f else .13f)

    fun blend(base: Int, tint: Int, amount: Float): Int {
        fun mix(x: Int, y: Int) = (x + (y - x) * amount).roundToInt().coerceIn(0, 255)
        fun part(shift: Int) = mix((base shr shift) and 0xFF, (tint shr shift) and 0xFF)
        return (base and 0xFF000000.toInt()) or (part(16) shl 16) or (part(8) shl 8) or part(0)
    }

    fun contrast(a: Int, b: Int): Double {
        val x = luminance(a)
        val y = luminance(b)
        return (maxOf(x, y) + 0.05) / (minOf(x, y) + 0.05)
    }

    private fun luminance(color: Int): Double {
        fun channel(value: Int): Double {
            val part = value / 255.0
            return if (part <= 0.03928) part / 12.92 else ((part + 0.055) / 1.055).pow(2.4)
        }
        return 0.2126 * channel((color shr 16) and 0xFF) + 0.7152 * channel((color shr 8) and 0xFF) + 0.0722 * channel(color and 0xFF)
    }
}
