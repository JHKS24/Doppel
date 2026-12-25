package local.androidrelay.companion.guard

internal object GuardCallSafety {
    fun reason(permitted: Boolean, inCall: () -> Boolean): String? {
        if (!permitted) return "phone_permission_revoked"
        return try { if (inCall()) "call" else null }
        catch (_: SecurityException) { "phone_permission_revoked" }
        catch (_: Exception) { "call_state_unavailable" }
    }
}
