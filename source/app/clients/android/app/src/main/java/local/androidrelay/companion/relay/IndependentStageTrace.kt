package local.androidrelay.companion.relay

import java.io.File

internal class IndependentStageTrace(private val run: String, private val role: String,
    private val directory: File, capacity: Int = 131072) {
    companion object {
        const val CAPTURE = 1; const val INPUT = 2; const val OUTPUT = 3
        const val HANDOFF = 4; const val COMPANION = 5; const val SEND = 6; const val SEND_COMPLETED = 7
        const val SOURCE_PTS = 20
        fun pts(packet: ByteArray): Long = integer(packet, 52, 8)
        fun integer(bytes: ByteArray, at: Int, size: Int): Long {
            var value = 0L
            for (i in at until at + size) value = (value shl 8) or (bytes[i].toLong() and 255)
            return value
        }
    }
    init { require(EngineStageRun.validRun(run) && EngineStageRun.validRun(role) && capacity > 0) }
    private val entries = LongArray(capacity * 4)
    private var cursor = 0; private var count = 0; private var overwritten = 0; private var closed = false
    private val epoch = System.currentTimeMillis() / 1000.0
    private val monotonic = System.nanoTime() / 1_000_000_000.0
    @Synchronized fun record(stage: Int, generation: Int, pts: Long, at: Long = System.nanoTime()) {
        if (closed) return
        entries[cursor] = generation.toLong(); entries[cursor + 1] = pts
        entries[cursor + 2] = stage.toLong(); entries[cursor + 3] = at
        cursor = (cursor + 4) % entries.size
        if (count == entries.size) overwritten++ else count += 4
    }
    @Synchronized fun finish() {
        if (closed) return
        closed = true
        check(directory.isDirectory || directory.mkdirs())
        val file = File(directory, "$run-$role-${java.util.UUID.randomUUID()}.csv")
        check(file.createNewFile())
        file.setReadable(false, false); file.setWritable(false, false)
        check(file.setReadable(true, role != "companion")); file.setWritable(true, true)
        file.bufferedWriter().use { out ->
            out.appendLine("# engine-stages-v1 run=$run records=${count / 4} epoch=$epoch monotonic=$monotonic end_epoch=${System.currentTimeMillis() / 1000.0} end_monotonic=${System.nanoTime() / 1_000_000_000.0} overwritten=$overwritten")
            out.appendLine("generation,pts_us,stage,monotonic_s")
            val first = if (count == entries.size) cursor else 0
            for (offset in 0 until count step 4) {
                val i = (first + offset) % entries.size
                out.appendLine("${entries[i]},${entries[i + 1]},${entries[i + 2]},${entries[i + 3] / 1_000_000_000.0}")
            }
        }
    }
}
