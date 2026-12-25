package local.androidrelay.companion.guard.shell;

public final class GuardReleaseReceipt {
    private GuardReleaseReceipt() { }
    public static String reportedReason(String fallback, String reported, boolean terminated) {
        if (terminated && "disabled".equals(fallback)) return fallback;
        if (java.util.Arrays.asList("display_changed", "drag", "local_release", "disabled", "locked", "call", "call_state_unavailable", "screen_off",
            "phone_permission_revoked", "system_interruption", "heartbeat_lost", "session_limit", "ui_timeout",
            "service_reconnected", "setup_touch", "desktop_stop", "permission_revoked", "service_lost", "input_incompatible", "panel_power_unavailable", "accessibility_conflict").contains(reported)
            && (!"desktop_stop".equals(reported) || !terminated)) return reported;
        return fallback;
    }
    public static String reason(String reported, boolean allowed, boolean permission, boolean locked, boolean call) {
        if (!allowed) return "disabled";
        if (!permission) return "phone_permission_revoked";
        if (locked) return "locked";
        return reported;
    }
}
