package local.androidrelay.companion.guard

enum class GuardReleaseReason(val wire: String) {
    NONE("none"), DRAG("drag"), LOCAL_RELEASE("local_release"), DISABLED("disabled"),
    LOCKED("locked"), UNLOCK_REQUIRED("unlock_required"), CALL("call"), CALL_STATE_UNAVAILABLE("call_state_unavailable"),
    PHONE_PERMISSION_REVOKED("phone_permission_revoked"), PERMISSION_REVOKED("permission_revoked"),
    ACCESSIBILITY_CONFLICT("accessibility_conflict"), INPUT_INCOMPATIBLE("input_incompatible"),
    SCREEN_OFF("screen_off"), DESKTOP_STOP("desktop_stop"), RESTORED("restored"), DISPLAY_CHANGED("display_changed"),
    SYSTEM_INTERRUPTION("system_interruption"), HEARTBEAT_LOST("heartbeat_lost"), SESSION_LIMIT("session_limit"),
    UI_TIMEOUT("ui_timeout"), SERVICE_RECONNECTED("service_reconnected"), SETUP_TOUCH("setup_touch"), UNKNOWN("unknown");

    companion object {
        fun fromWire(reason: String) = entries.firstOrNull { it.wire == reason } ?: UNKNOWN
    }
}
