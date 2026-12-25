package local.androidrelay.companion.product

import java.util.Locale

internal object ProductSize {
    private val units = listOf("B", "KB", "MB", "GB", "TB")

    fun parts(bytes: Long, base: Int = 1_000): Pair<String, String> {
        var value = bytes.coerceAtLeast(0).toDouble()
        var unit = 0
        while (value >= 999.5 && unit < units.lastIndex) { value /= base; unit++ }
        val whole = unit == 0 || value >= 99.95 || unit == 1 && value >= 9.95
        return String.format(Locale.US, if (whole) "%.0f" else "%.1f", value) to units[unit]
    }

    fun text(bytes: Long, base: Int = 1_000) = parts(bytes, base).let { (number, unit) -> "$number $unit" }
}
