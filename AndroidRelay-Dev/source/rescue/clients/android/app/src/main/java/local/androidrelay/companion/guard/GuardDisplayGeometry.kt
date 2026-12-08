package local.androidrelay.companion.guard

data class GuardDisplayGeometry(val width: Int, val height: Int, val densityDpi: Int) {
    init { require(width > 0 && height > 0 && densityDpi > 0) }
    val extent: Int get() = maxOf(width, height)

    fun canKeepCaptureProbeFor(next: GuardDisplayGeometry): Boolean = this == next

    fun canReuseFor(next: GuardDisplayGeometry): Boolean =
        densityDpi == next.densityDpi &&
            minOf(width, height) == minOf(next.width, next.height) && extent == next.extent
}
