import AndroidRelayCore

enum ScreenOperationFailure: Equatable, Sendable {
    case gateway(GatewayError)
    case capabilityRequired
    case phoneUpdateRequired
    case notConnected
    case deviceChanged
    case cancelled
    case unavailable

    var offersConnectionRepair: Bool {
        switch self {
        case .unavailable, .gateway(.timedOut), .gateway(.closed): return true
        case .gateway(.rejected(let code)):
            return code == .unavailable || code == .shell_bootstrap_required || code == .busy || code == .expired
        default: return false
        }
    }

    static func classify(_ error: Error) -> Self {
        if let gateway = error as? GatewayError { return .gateway(gateway) }
        if error is CancellationError { return .cancelled }
        if case MirrorLabAuxiliaryBootstrapError.readinessRefused = error { return .gateway(.rejected(.permission)) }
        if case ConnectionEngineError.authentication = error { return .gateway(.rejected(.authentication)) }
        if case V2Error.capabilityRequired = error { return .capabilityRequired }
        if case ConnectionEngineError.phoneUpdateRequired = error { return .phoneUpdateRequired }
        if case RelayADBTunnelError.helperOperationRequired = error { return .phoneUpdateRequired }
        if case ProductError.changedDevice = error { return .deviceChanged }
        if case ProductError.notConnected = error { return .notConnected }
        if case ProductError.remote(let rawCode) = error, let code = V2ErrorCode(rawValue: rawCode) {
            return .gateway(.rejected(code))
        }
        return .unavailable
    }
}

enum PhoneWakeOutcome: Equatable, Sendable {
    case requested
    case confirmed
    case failed(ScreenOperationFailure)
}

enum MirrorCommandRecovery: Equatable {
    case closing(processID: Int32, reason: MirrorCommandFailure)
    case closed(processID: Int32, reason: MirrorCommandFailure)
    case closeUnconfirmed(processID: Int32, reason: MirrorCommandFailure)
}

enum ScreenPreparationDiagnosticStage: Int64, Sendable {
    case target = 1, tool, stream, options, wake, rendererLaunch, rendererReadiness, gatewayAdmission
    case remoteGuardStart
}

enum ScreenGatewayDiagnosticStage: Int64, Sendable {
    case inbox = 1, mediaValidation, rendererAttach, rendererWrite
    case videoEnd, audioEnd, controlEnd, rendererHandoff
    case controlRead, controlSend, controlAcknowledgement
}

enum ScreenPreparationDiagnosticReason: Int64, Sendable {
    case unavailable = 1, capability, updatePhone, notConnected, deviceChanged, cancelled
    case gatewayTimeout = 11, gatewayClosed, directUnavailable, wrongRoute, sequence, unsupportedProfile
    case phonePermission = 21, phoneUnavailable, phoneBusy, phoneExpired, phoneAuthentication
    case phoneUnsupported, phoneInvalid, phoneOther
    case wireSize = 41, wireInvalid
    case guardDisabled = 51, guardAccessibilityRequired, guardUnsupportedAndroid, guardUnlockRequired
    case guardPhonePermission, guardCall, guardAccessibilityConflict, guardScreenNotOn, guardStaleSession
    case guardAlreadyActive, guardUITimeout, guardExpired, guardReplayedPulse, guardPermission, guardBusy
    case guardInvalid, guardReplay, guardSize, guardUnsupportedOperation, guardOverlayUnavailable, guardUnavailable

    static func classify(_ error: Error) -> Self {
        if case ScreenGuardError.rejected(let reason) = error {
            switch reason {
            case "guard_disabled": return .guardDisabled
            case "accessibility_required": return .guardAccessibilityRequired
            case "unsupported_android": return .guardUnsupportedAndroid
            case "unlock_required": return .guardUnlockRequired
            case "phone_permission": return .guardPhonePermission
            case "call": return .guardCall
            case "accessibility_conflict": return .guardAccessibilityConflict
            case "screen_not_on": return .guardScreenNotOn
            case "stale_session": return .guardStaleSession
            case "already_active": return .guardAlreadyActive
            case "ui_timeout": return .guardUITimeout
            case "expired": return .guardExpired
            case "replayed_pulse": return .guardReplayedPulse
            case "permission": return .guardPermission
            case "busy": return .guardBusy
            case "invalid": return .guardInvalid
            case "replay": return .guardReplay
            case "size": return .guardSize
            case "unsupported_operation": return .guardUnsupportedOperation
            case "overlay_unavailable": return .guardOverlayUnavailable
            case "unavailable": return .guardUnavailable
            default: return .unavailable
            }
        }
        if error as? V2Error == .size { return .wireSize }
        if error as? V2Error == .invalid { return .wireInvalid }
        switch ScreenOperationFailure.classify(error) {
        case .capabilityRequired: return .capability
        case .phoneUpdateRequired: return .updatePhone
        case .notConnected: return .notConnected
        case .deviceChanged: return .deviceChanged
        case .cancelled: return .cancelled
        case .unavailable: return .unavailable
        case .gateway(let gateway):
            switch gateway {
            case .timedOut: return .gatewayTimeout
            case .closed: return .gatewayClosed
            case .directUnavailable: return .directUnavailable
            case .wrongRoute: return .wrongRoute
            case .sequence: return .sequence
            case .unsupportedProfile: return .unsupportedProfile
            case .rejected(let code):
                switch code {
                case .permission: return .phonePermission
                case .unavailable: return .phoneUnavailable
                case .busy: return .phoneBusy
                case .expired: return .phoneExpired
                case .authentication, .downgrade_refused, .replay: return .phoneAuthentication
                case .capability_required, .unsupported_operation, .unsupported_version, .update_phone:
                    return .phoneUnsupported
                case .invalid, .size: return .phoneInvalid
                default: return .phoneOther
                }
            }
        }
    }
}
