package local.androidrelay.companion.adb

internal enum class RetainedShellEnd(val code: Int) {
    NORMAL(1), OWNER_DIED(2), OWNER_REVOKED(3), LEASE_EXPIRED(4), HEARTBEAT_ERROR(5),
    EXPLICIT_REVOKE(6), STARTUP_FAILED(7), SUCCESSOR(8)
}
