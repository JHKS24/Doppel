package local.androidrelay.companion.relay

internal object IndependentOutputGeometry {
    fun valid(expectedWidth: Int, expectedHeight: Int, width: Int, height: Int, crop: List<Int?>): Boolean {
        if (width !in 64..8192 || height !in 64..8192 || crop.size != 4) return false
        if (crop.all { it == null }) return width == expectedWidth && height == expectedHeight
        if (crop.any { it == null }) return false
        val left = crop[0]!!; val right = crop[1]!!; val top = crop[2]!!; val bottom = crop[3]!!
        return left in 0 until width && right in left until width && top in 0 until height && bottom in top until height &&
            right - left + 1 == expectedWidth && bottom - top + 1 == expectedHeight
    }
}
