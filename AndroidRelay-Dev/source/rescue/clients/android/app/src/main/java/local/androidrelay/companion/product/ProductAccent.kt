package local.androidrelay.companion.product

import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.graphics.Color
import android.view.View
import kotlin.math.pow

internal enum class AccentPreset(val code: String, val label: String, val light: Int, val dark: Int) {
    BLUE("blue", "파랑", 0xFF2160E3.toInt(), 0xFF78A6FF.toInt()),
    GREEN("green", "초록", 0xFF16794A.toInt(), 0xFF57D392.toInt()),
    TEAL("teal", "청록", 0xFF0F766E.toInt(), 0xFF2DD4BF.toInt()),
    ORANGE("orange", "주황", 0xFFBC3F0B.toInt(), 0xFFFB923C.toInt()),
    RED("red", "빨강", 0xFFC62828.toInt(), 0xFFFF8A80.toInt()),
    PINK("pink", "분홍", 0xFFC2185B.toInt(), 0xFFF472B6.toInt()),
    PURPLE("purple", "보라", 0xFF6D28D9.toInt(), 0xFFA78BFA.toInt()),
    GRAPHITE("graphite", "회색", 0xFF4B5563.toInt(), 0xFFB4BDCB.toInt());

    fun color(dark: Boolean) = if (dark) this.dark else light

    companion object {
        val default = BLUE
        fun parse(code: String?): AccentPreset = entries.firstOrNull { it.code == code } ?: default
    }
}

internal object ProductAccent {
    private const val KEY = "accent"

    fun current(settings: ProductSettings): AccentPreset = current(settings.prefs)

    fun current(prefs: android.content.SharedPreferences): AccentPreset = AccentPreset.parse(prefs.getString(KEY, null))

    fun shown(prefs: android.content.SharedPreferences): AccentPreset = current(prefs)

    fun current(context: Context): AccentPreset =
        AccentPreset.parse(context.getSharedPreferences("product.v1", Context.MODE_PRIVATE).getString(KEY, null))

    fun set(settings: ProductSettings, preset: AccentPreset) = set(settings.prefs, preset)

    fun set(prefs: android.content.SharedPreferences, preset: AccentPreset) {
        prefs.edit().putString(KEY, preset.code).apply()
    }

    fun color(context: Context, dark: Boolean): Int = current(context).color(dark)

    private val dark = 0xFF171B22.toInt()

    fun onAccent(accent: Int): Int = onAccentText(accent)

    fun onAccentText(accent: Int): Int = if (contrast(Color.WHITE, accent) >= contrast(dark, accent)) Color.WHITE else dark

    fun choiceTextColor(selected: Boolean, accent: Int, label: Int): Int = if (selected) onAccentText(accent) else label

    fun blend(base: Int, tint: Int, amount: Float): Int {
        fun mix(x: Int, y: Int) = (x + (y - x) * amount).toInt().coerceIn(0, 255)
        fun part(shift: Int) = mix((base shr shift) and 0xFF, (tint shr shift) and 0xFF)
        return (base and 0xFF000000.toInt()) or (part(16) shl 16) or (part(8) shl 8) or part(0)
    }

    fun contrast(a: Int, b: Int): Double {
        val x = luminance(a); val y = luminance(b)
        return (maxOf(x, y) + 0.05) / (minOf(x, y) + 0.05)
    }

    private fun luminance(color: Int): Double {
        fun channel(v: Int): Double { val c = v / 255.0; return if (c <= 0.03928) c / 12.92 else ((c + 0.055) / 1.055).pow(2.4) }
        return 0.2126 * channel(((color shr 16) and 0xFF)) + 0.7152 * channel(((color shr 8) and 0xFF)) + 0.0722 * channel((color and 0xFF))
    }

    fun tint(dialog: AlertDialog, accent: Int) {
        listOf(AlertDialog.BUTTON_POSITIVE, AlertDialog.BUTTON_NEGATIVE, AlertDialog.BUTTON_NEUTRAL)
            .mapNotNull { dialog.getButton(it) }.forEach { it.setTextColor(accent) }
        dialog.listView?.let { list ->
            list.setOnHierarchyChangeListener(object : android.view.ViewGroup.OnHierarchyChangeListener {
                override fun onChildViewAdded(parent: View?, child: View?) { (child as? android.widget.CheckedTextView)?.checkMarkTintList = android.content.res.ColorStateList.valueOf(accent) }
                override fun onChildViewRemoved(parent: View?, child: View?) = Unit
            })
        }
    }

}
