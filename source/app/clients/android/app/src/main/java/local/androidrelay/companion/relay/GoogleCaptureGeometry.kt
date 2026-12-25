package local.androidrelay.companion.relay

internal object GoogleCaptureGeometry {
    fun changed(previous: IntArray, next: IntArray, projection: Boolean): Boolean = if (projection && previous.size == 3 && next.size == 3) previous[0] != next[0] || previous[1] != next[1] else !previous.contentEquals(next)
    fun fit(width: Int, height: Int, maxSize: Int): Pair<Int, Int>? =
        exact(width, height, maxSize) ?: fitComposited(width, height, maxSize)?.let { (w, h) -> w / 8 * 8 to h / 8 * 8 }

    private fun exact(width: Int, height: Int, maxSize: Int): Pair<Int, Int>? {
        if (width !in 64..8192 || height !in 64..8192 || maxSize !in 320..2560) return null
        val divisor = gcd(width, height)
        val unitWidth = width / divisor
        val unitHeight = height / divisor
        val step = lcm(8 / gcd(unitWidth, 8), 8 / gcd(unitHeight, 8))
        val maximumScale = minOf(divisor, maxSize / maxOf(unitWidth, unitHeight))
        val scale = maximumScale / step * step
        if (scale <= 0) return null
        val result = unitWidth * scale to unitHeight * scale
        return result.takeIf { it.first >= 64 && it.second >= 64 && maxOf(it.first, it.second) <= maxSize }
    }

    fun fitAdaptive(width: Int, height: Int, requestedSize: Int, admittedSize: Int): Pair<Int, Int>? {
        exact(width, height, requestedSize)?.let { return it }
        val admitted = exact(width, height, admittedSize) ?: return fit(width, height, minOf(requestedSize, admittedSize))
        val divisor = gcd(admitted.first, admitted.second)
        val unitWidth = admitted.first / divisor
        val unitHeight = admitted.second / divisor
        val step = lcm(8 / gcd(unitWidth, 8), 8 / gcd(unitHeight, 8))
        val scale = maxOf(step, ((64 + minOf(unitWidth, unitHeight) - 1) / minOf(unitWidth, unitHeight) + step - 1) / step * step)
        return (unitWidth * scale to unitHeight * scale)
    }

    fun fitComposited(width: Int, height: Int, maxSize: Int): Pair<Int, Int>? {
        if (width !in 64..8192 || height !in 64..8192 || maxSize !in 320..2560) return null
        val scale = minOf(1.0, maxSize.toDouble() / maxOf(width, height))
        val w = ((width * scale).toInt() / 2 * 2).coerceAtLeast(2)
        val h = ((height * scale).toInt() / 2 * 2).coerceAtLeast(2)
        return (w to h).takeIf { w >= 64 && h >= 64 }
    }

    private tailrec fun gcd(a: Int, b: Int): Int = if (b == 0) a else gcd(b, a % b)
    private fun lcm(a: Int, b: Int): Int = a / gcd(a, b) * b
}

