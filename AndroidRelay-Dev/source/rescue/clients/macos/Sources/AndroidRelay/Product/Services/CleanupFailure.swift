import AndroidRelayCore
import Foundation

enum CleanupFailure: Error, Equatable, Sendable {
    case phoneUnreachable
    case rejected(V2ErrorCode)
    case commandRejected(Int32)
    case capabilityRequired
    case deviceChanged
    case storage
    case cancelled
    case invalidState
    case unavailable

    static func classify(_ error: Error) -> Self {
        if let failure = error as? Self { return failure }
        switch error {
        case GatewayError.rejected(let code): return .rejected(code)
        case GatewayError.closed, GatewayError.timedOut, GatewayError.directUnavailable,
            ProductError.notConnected, CompanionUpdateError.notConnected, CommandRunnerError.timeout:
            return .phoneUnreachable
        case ProductError.changedDevice, CompanionUpdateError.changedDevice: return .deviceChanged
        case V2Error.capabilityRequired, ConnectionEngineError.phoneUpdateRequired,
            RelayADBTunnelError.helperOperationRequired:
            return .capabilityRequired
        case CommandRunnerError.commandFailed(_, let code, _): return .commandRejected(code)
        case is CocoaError, is POSIXError, is DecodingError, PreviewDiskCache.Failure.unsafeDirectory:
            return .storage
        case is CancellationError: return .cancelled
        case is V2Error, GatewayError.wrongRoute, GatewayError.sequence: return .invalidState
        case GatewayError.unsupportedProfile: return .capabilityRequired
        default: return .unavailable
        }
    }
}
