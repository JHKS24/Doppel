package local.androidrelay.companion.relay

internal interface RelayNativeConnection {
    val split: Boolean
    val expiring: Boolean
    fun start(): Int
    fun description(sdp: String, type: String, association: Int = 0): Int
    fun candidate(candidate: String, mid: String, association: Int = 0): Int
    fun send(lane: Int, bytes: ByteArray): Int
    fun sendPrepared(lane: Int, reserved: Int, seal: () -> ByteArray?): Int
    fun sendVideo(lane: Int, reserved: Int, seal: () -> ByteArray?): Int
    fun statistics(): LongArray?
    fun videoStatistics(): LongArray?
    fun sendMetrics(lane: Int): LongArray?
    fun receiveMetrics(lane: Int): LongArray?
    fun sctpProcessMetrics(): LongArray?
    fun close()
}

internal class RelayNativeSetupFailure : IllegalStateException("native_allocation_failed")

internal class RelayNativePeer(private val profile: Int = 0, override val split: Boolean = false, override val expiring: Boolean = false, private val event: (Event) -> Unit) : RelayNativeConnection {
    data class Event(val kind: Int, val lane: Int, val first: String, val second: String,
                     val bytes: ByteArray, val value: Long, val association: Int = 0)
    private val selectedProfile = (if (split) 1 else profile).also { require(!expiring || split) { "invalid" } }
    private var handle = allocate { if (selectedProfile == 0) nativeCreate() else nativeCreateProfile(selectedProfile) }
    @Volatile private var video: RelayNativePeer? = null
    init {
        if (split) try { video = RelayNativePeer(profile = if (expiring) 3 else 2, event = event) }
        catch (error: Throwable) { close(); throw error }
    }
    @Synchronized override fun start(): Int { val result = nativeStart(handle); return if (result == 0) video?.start() ?: 0 else result }
    @Synchronized override fun description(sdp: String, type: String, association: Int): Int {
        if (association == 2) return video?.description(sdp, type) ?: -2
        if (association != (if (split) 1 else 0)) return -2
        return nativeDescription(handle, sdp, type)
    }
    @Synchronized override fun candidate(candidate: String, mid: String, association: Int): Int {
        if (association == 2) return video?.candidate(candidate, mid) ?: -2
        if (association != (if (split) 1 else 0)) return -2
        return nativeCandidate(handle, candidate, mid)
    }
    override fun send(lane: Int, bytes: ByteArray): Int =
        if (split && lane == 3) video?.send(lane, bytes) ?: -1
        else synchronized(this) { nativeSend(handle, lane, bytes) }
    override fun sendVideo(lane: Int, reserved: Int, seal: () -> ByteArray?): Int =
        sendPrepared(lane, reserved, seal)
    override fun sendPrepared(lane: Int, reserved: Int, seal: () -> ByteArray?): Int =
        if (split && lane == 3) video?.sendPrepared(lane, reserved, seal) ?: -1
        else synchronized(this) {
            admitPrepared(lane, reserved, { nativeBufferedAmount(handle, lane) }, seal) {
                nativeSend(handle, lane, it)
            }
        }
    @Synchronized override fun statistics(): LongArray? = nativeStatistics(handle)
    @Synchronized override fun videoStatistics(): LongArray? = video?.statistics()
    @Synchronized override fun sendMetrics(lane: Int): LongArray? = if (split && lane == 3) video?.sendMetrics(lane) else nativeSendMetrics(handle, lane)
    @Synchronized override fun receiveMetrics(lane: Int): LongArray? = if (split && lane == 3) video?.receiveMetrics(lane) else nativeReceiveMetrics(handle, lane)
    @Synchronized override fun sctpProcessMetrics(): LongArray? = nativeSctpProcessMetrics(handle)
    @Synchronized override fun close() { video?.close(); video = null; val previous = handle; handle = 0; if (previous != 0L) nativeClose(previous) }

    @Suppress("unused") private fun onNativeEvent(kind: Int, lane: Int, first: String, second: String,
                                                bytes: ByteArray, value: Long) {
        event(Event(kind, lane, first, second, bytes, value, if (selectedProfile == 3) 2 else selectedProfile))
    }
    private external fun nativeCreate(): Long
    private external fun nativeCreateProfile(profile: Int): Long
    private external fun nativeStart(handle: Long): Int
    private external fun nativeDescription(handle: Long, sdp: String, type: String): Int
    private external fun nativeCandidate(handle: Long, candidate: String, mid: String): Int
    private external fun nativeSend(handle: Long, lane: Int, bytes: ByteArray): Int
    private external fun nativeBufferedAmount(handle: Long, lane: Int): Int
    private external fun nativeStatistics(handle: Long): LongArray?
    private external fun nativeSendMetrics(handle: Long, lane: Int): LongArray?
    private external fun nativeReceiveMetrics(handle: Long, lane: Int): LongArray?
    private external fun nativeSctpProcessMetrics(handle: Long): LongArray?
    private external fun nativeClose(handle: Long)
    companion object {
        const val FORMAT = "native-rtc-e2e-v1"
        val available = runCatching { System.loadLibrary("android_relay_rtc") }.isSuccess
        internal fun allocate(create: () -> Long): Long = create().also { if (it == 0L) throw RelayNativeSetupFailure() }
        internal fun admitPrepared(lane: Int, reserved: Int, buffered: () -> Int,
            seal: () -> ByteArray?, send: (ByteArray) -> Int): Int {
            val limit = when (lane) { 0, 3 -> 64 * 1024; 1 -> 128 * 1024; 2 -> 4 * 1024; else -> return -2 }
            val maximumFrame = minOf(64 * 1024, limit)
            val waiting = buffered()
            if (waiting < 0) return -1
            if (waiting.toLong() + minOf(reserved, maximumFrame) > limit) return -3
            val frame = seal() ?: return 1
            if (frame.size > maximumFrame) return -2
            return send(frame)
        }
    }
}
