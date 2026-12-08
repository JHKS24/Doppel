package local.androidrelay.companion.relay

internal object IndependentTransportTrial {
    const val ASSOCIATION_CAPABILITY = "independentVideoAssociationV1"
    const val EXPIRY_CAPABILITY = "independentVideoExpiryV1"
    fun association(value: String?, split: Boolean, selected: Boolean): Int {
        if (!split) { require(value == null) { "invalid" }; return 0 }
        require(selected) { "capability_required" }
        return when (value) { "control" -> 1; "video" -> 2; else -> error("invalid") }
    }
}
