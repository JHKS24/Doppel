package local.androidrelay.companion.product

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.BitmapDrawable
import android.graphics.drawable.Drawable
import local.androidrelay.companion.notifications.NotificationPostingApp

internal object DoppLook {
    const val HIGH_LIGHT = ProductTheme.LIGHT_DANGER
    const val HIGH_DARK = ProductTheme.DARK_DANGER
    private val warm = setOf(AccentPreset.RED, AccentPreset.PINK, AccentPreset.ORANGE)

    fun high(dark: Boolean) = if (dark) HIGH_DARK else HIGH_LIGHT

    fun normal(accent: AccentPreset, dark: Boolean): Int =
        (if (accent in warm) AccentPreset.BLUE else accent).link(dark)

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

    fun icon(context: Context, pkg: String?, appID: String?): Drawable? {
        if (pkg.isNullOrBlank()) return null
        if (NotificationPostingApp.web(pkg)) {
            val profile = appID?.substringAfter('/', "")?.takeIf { it.isNotEmpty() }
            val id = if (profile == null) pkg else "$pkg@$profile"
            runCatching { ProductDevice.webIcon(context, ProductIconSource(id)) }.getOrNull()?.let { return it.second }
            val image = Bitmap.createBitmap(96, 96, Bitmap.Config.ARGB_8888)
            ProductGlyphs.draw(Canvas(image), "globe", ProductGlyphs.paint(ProductTheme.ICON_FALLBACK), 96f, 96f)
            return BitmapDrawable(context.resources, image)
        }
        return runCatching { context.packageManager.getApplicationIcon(pkg) }.getOrNull()
    }

    fun hasIcon(context: Context, pkg: String): Boolean = pkg.isNotBlank() &&
        (NotificationPostingApp.web(pkg) || runCatching { context.packageManager.getApplicationInfo(pkg, 0) }.isSuccess)

    fun bitmap(drawable: Drawable, context: Context): Bitmap =
        bitmap(drawable, (64 * context.resources.displayMetrics.density).toInt().coerceAtLeast(1))

    fun bitmap(drawable: Drawable, edge: Int): Bitmap = Bitmap.createBitmap(edge, edge, Bitmap.Config.ARGB_8888).also {
        val wide = drawable.intrinsicWidth.coerceAtLeast(1)
        val tall = drawable.intrinsicHeight.coerceAtLeast(1)
        val longest = maxOf(wide, tall)
        val left = (edge - edge * wide / longest) / 2
        val top = (edge - edge * tall / longest) / 2
        drawable.setBounds(left, top, edge - left, edge - top)
        drawable.draw(Canvas(it))
    }
}
