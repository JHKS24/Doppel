package local.androidrelay.companion.relay
internal object WebSocketFrameAdmission {
    fun permits(frames: Int, bytes: Long, size: Int, limit: Long): Boolean = frames in 0 until 62 && size >= 0 && bytes >= 0 && bytes <= limit - size
}
