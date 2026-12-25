package local.androidrelay.companion.relay

internal object CompositedPhysicalGeometry {
    fun read(modern: Pair<Int, Int>?, legacy: () -> Pair<Int, Int>, rotation: Int): IntArray {
        val (width, height) = modern ?: legacy()
        return intArrayOf(width, height, rotation)
    }
}
