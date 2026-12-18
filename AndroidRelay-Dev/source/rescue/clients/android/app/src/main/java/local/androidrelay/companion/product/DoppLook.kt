package local.androidrelay.companion.product

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.Drawable
import java.util.concurrent.ConcurrentHashMap

internal object DoppLook {
    const val HIGH_LIGHT = 0xFFD92D20.toInt()
    const val HIGH_DARK = 0xFFFF8A80.toInt()
    const val CALM_LIGHT = 0xFF2160E3.toInt()
    const val CALM_DARK = 0xFF78A6FF.toInt()
    private val warm = setOf(AccentPreset.RED, AccentPreset.PINK, AccentPreset.ORANGE)
    private val icons = ConcurrentHashMap<String, Drawable>()
    private val missing = ConcurrentHashMap.newKeySet<String>()

    fun high(dark: Boolean) = if (dark) HIGH_DARK else HIGH_LIGHT

    fun normal(accent: AccentPreset, dark: Boolean): Int =
        if (accent in warm) (if (dark) CALM_DARK else CALM_LIGHT) else accent.color(dark)

    fun bar(level: Int, accent: AccentPreset, dark: Boolean): Int? = when (level) {
        DoppLevel.HIGH -> high(dark)
        DoppLevel.NORMAL -> normal(accent, dark)
        else -> null
    }

    fun bar(context: Context, level: Int, dark: Boolean): Int? = bar(level, ProductAccent.current(context), dark)

    fun wash(dark: Boolean, base: Int): Int {
        val share = if (dark) 0.12f else 0.08f
        val red = high(dark)
        fun mix(shift: Int): Int {
            val over = (red shr shift) and 0xFF
            val under = (base shr shift) and 0xFF
            return Math.round(under + (over - under) * share) and 0xFF
        }
        return (0xFF shl 24) or (mix(16) shl 16) or (mix(8) shl 8) or mix(0)
    }

    fun icon(context: Context, pkg: String?): Drawable? {
        if (pkg.isNullOrBlank() || pkg in missing) return null
        icons[pkg]?.let { return it }
        val found = runCatching { context.packageManager.getApplicationIcon(pkg) }.getOrNull()
        if (found == null) missing += pkg else icons[pkg] = found
        return found
    }

    fun bitmap(drawable: Drawable, context: Context): Bitmap {
        val edge = (64 * context.resources.displayMetrics.density).toInt().coerceAtLeast(1)
        return Bitmap.createBitmap(edge, edge, Bitmap.Config.ARGB_8888).also {
            val canvas = Canvas(it)
            drawable.setBounds(0, 0, edge, edge)
            drawable.draw(canvas)
        }
    }
}
