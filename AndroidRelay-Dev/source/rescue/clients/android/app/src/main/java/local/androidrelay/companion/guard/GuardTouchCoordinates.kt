package local.androidrelay.companion.guard

object GuardTouchCoordinates {
    fun map(x: Float, y: Float, rotation: Int, width: Int, height: Int): Pair<Float, Float> {
        require(x.isFinite() && y.isFinite() && x in 0f..1f && y in 0f..1f && width > 0 && height > 0)
        val point = when(rotation) {
            0 -> x to y
            1 -> y to (1f - x)
            2 -> (1f - x) to (1f - y)
            3 -> (1f - y) to x
            else -> error("display_changed")
        }
        return point.first * (width - 1) to point.second * (height - 1)
    }
}
