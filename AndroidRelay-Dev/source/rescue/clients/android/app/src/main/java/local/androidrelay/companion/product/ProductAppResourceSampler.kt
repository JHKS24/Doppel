package local.androidrelay.companion.product

import android.os.Debug
import android.os.Process
import android.os.SystemClock

internal class ProductAppResourceSampler(
    maximumGapMilliseconds: Long = 10_000,
    private val pid: () -> Int = Process::myPid,
    private val cpuTime: () -> Long = Process::getElapsedCpuTime,
    private val memory: () -> Long = { Debug.MemoryInfo().also(Debug::getMemoryInfo).totalPss.toLong() * 1024 },
) {
    private val delta = ProductResourceCpuDelta(maximumGapMilliseconds)
    @Synchronized fun sample(wall: Long = System.currentTimeMillis(), mono: Long = SystemClock.elapsedRealtime()): ProductAppResourceSample {
        val cpu = runCatching { delta.read(pid(), cpuTime(), mono) }.getOrNull()
        val bytes = runCatching { memory().takeIf { it >= 0 } }.getOrNull()
        return ProductAppResourceSample(cpu, bytes, wall)
    }
}

internal data class ProductAppResourceSample(val cpuPercent: Double?, val memoryBytes: Long?, val sampledAtMilliseconds: Long)
