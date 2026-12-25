import AndroidRelayCore

enum MirrorCloseReason: Sendable {
    case user, applicationQuit, recovery, transportFailure, deviceChanged
    var appliesSelectedProtectionAction: Bool {
        self == .user || self == .applicationQuit || self == .deviceChanged
    }
}

enum ScreenGuardReleaseActionState: Equatable {
    case none
    case awaitingRelease(ScreenGuardReleaseBehavior)
    case requested(ScreenGuardReleaseBehavior)
    case acknowledged(ScreenGuardReleaseBehavior)
    case failed(ScreenGuardReleaseBehavior)
    case unconfirmed(ScreenGuardReleaseBehavior)
}
