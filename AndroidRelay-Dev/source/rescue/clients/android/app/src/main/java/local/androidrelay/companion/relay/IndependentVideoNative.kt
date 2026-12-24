package local.androidrelay.companion.relay

internal object IndependentVideoNative {
    interface ReceiverCallbacks {
        fun onFrame(id: Long, pts: Long, keyframe: Boolean, bytes: ByteArray): Boolean
        fun onRecovery()
    }
    var available = runCatching { System.loadLibrary("independent_video") }.isSuccess
        private set
    fun loadAuthenticatedShellAPK(apk: String) {
        check(android.os.Process.myUid() == 2000 && android.os.Process.is64Bit()) { "permission" }
        if (!available) {
            System.load("$apk!/lib/arm64-v8a/libindependent_video.so")
            available = true
        }
    }
    external fun config(session: ByteArray, generation: Int, width: Int, height: Int, extra: ByteArray, quarterTurns: Int = 0, codec: Int = 1): ByteArray?
    external fun packetize(config: ByteArray, id: Long, reference: Long, pts: Long, keyframe: Boolean, frame: ByteArray): Array<ByteArray>?
    external fun receiverCreate(config: ByteArray, callbacks: ReceiverCallbacks): Long
    external fun receiverFeed(handle: Long, packet: ByteArray, now: Long): Int
    external fun receiverTick(handle: Long, now: Long, recover: Boolean): Int
    external fun receiverDelay(handle: Long, now: Long): Long
    external fun receiverDestroy(handle: Long)
}
