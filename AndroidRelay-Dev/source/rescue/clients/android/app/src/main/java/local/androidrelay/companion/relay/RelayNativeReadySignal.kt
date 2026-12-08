package local.androidrelay.companion.relay

internal object RelayNativeReadySignal {
    const val CAPABILITY = "nativePeerReadyV1"
    fun permits(type: String, lane: Int, association: Int, negotiated: Boolean): Boolean =
        negotiated && type == "ready" && lane == 0 && association in 0..1
}
