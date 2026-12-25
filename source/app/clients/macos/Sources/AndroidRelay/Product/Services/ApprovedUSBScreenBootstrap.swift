import AndroidRelayCore
import Foundation

enum ApprovedUSBScreenBootstrap {
    enum Milestone: Int64 { case began = 9_300_070, prepared, usbClosed, networkReacquiring, failed }
    static func permits(_ policy: ProductPolicy) -> Bool {
        policy.connectionPermitted && policy.permits(.screen)
    }
    static func isRequired(_ error: Error) -> Bool {
        switch error {
        case GatewayError.rejected(.shell_bootstrap_required), ScreenGuardError.rejected("shell_bootstrap_required"):
            return true
        default: return false
        }
    }
}
