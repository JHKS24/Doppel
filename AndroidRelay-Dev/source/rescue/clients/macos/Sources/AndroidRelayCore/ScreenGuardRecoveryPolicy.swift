import Foundation

public enum ScreenGuardRecoveryPolicy {
    public static func automaticallyRearms(_ reason: String) -> Bool {
        [
            "call_state_unavailable", "system_interruption", "heartbeat_lost", "session_limit", "ui_timeout",
            "service_reconnected",
        ].contains(reason)
    }
}
