import CryptoKit
import Foundation

public enum ConnectionFailure: String, Sendable {
    case authentication, replay, format, clock, unsupported, permission, transport, cancellation
    public var isPermanent: Bool { self == .authentication || self == .unsupported }
    public static func classify(_ error: Error) -> Self {
        if case ProductError.remote(let code) = error {
            if ["permission", "disabled", "paused"].contains(code) { return .permission }
            if ["unsupported", "unsupported_operation", "unsupported_version", "update_phone"].contains(code) {
                return .unsupported
            }
        }
        if let failure = error as? MirrorEngineFailure {
            switch failure {
            case .missingCapabilities, .unvalidatedComposition: return .unsupported
            case .captureConsentRequired, .gatewayRejected("permission"): return .permission
            default: break
            }
        }
        if error as? NativeLANBridgeError == .localNetworkDenied { return .permission }
        if error is CancellationError { return .cancellation }
        if error is CryptoKitError { return .authentication }
        if let error = error as? RelayFrameCipherError {
            switch error {
            case .invalidKey, .authenticationFailed: return .authentication
            default: return .format
            }
        }
        if let error = error as? V2Error {
            switch error {
            case .authentication, .downgradeRefused: return .authentication
            case .replay: return .replay
            case .invalid, .size: return .format
            case .updatePhone, .unsupportedVersion, .capabilityRequired: return .unsupported
            default: return .transport
            }
        }
        if let error = error as? ConnectionEngineError {
            switch error {
            case .phoneUpdateRequired: return .unsupported
            case .authentication, .insecureProvisioning: return .authentication
            default: return .transport
            }
        }
        if let error = error as? RelayWebSocketError {
            switch error {
            case .replayedEnvelope: return .replay
            case .invalidEnvelope, .frameTooLarge, .plaintextRejected: return .format
            default: return .transport
            }
        }
        if error is DecodingError { return .format }
        return .transport
    }
}
