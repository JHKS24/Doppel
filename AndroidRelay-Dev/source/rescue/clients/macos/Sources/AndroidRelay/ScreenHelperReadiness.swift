import AndroidRelayCore
import Foundation

public struct MirrorShellReadiness: Sendable, Equatable {
    public let approved: Bool
    public let screenEnabled: Bool
    public let ready: Bool?
    public let interactive: Bool?
    public let screenGuard: ScreenGuardReply?
    init(_ status: ProductStatus) {
        approved = status.phoneAdbPaired == true
        screenEnabled = status.connected && status.policy["screen"] == true
        ready = status.phoneAdbReady
        interactive = status.isInteractive
        screenGuard = status.screenGuard
    }
    init(
        approved: Bool, screenEnabled: Bool, ready: Bool?, interactive: Bool? = nil,
        screenGuard: ScreenGuardReply? = nil
    ) {
        self.approved = approved
        self.screenEnabled = screenEnabled
        self.ready = ready
        self.interactive = interactive
        self.screenGuard = screenGuard
    }
    var canRetry: Bool { approved && screenEnabled && ready == true }
    var needsBootstrap: Bool { approved && screenEnabled && ready == false }
}
