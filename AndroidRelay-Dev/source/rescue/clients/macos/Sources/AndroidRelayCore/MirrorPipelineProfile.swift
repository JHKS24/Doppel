import Foundation

public enum MirrorEngineFailure: Error, Codable, Equatable, Sendable {
    case missingCapabilities([String]), unvalidatedComposition, sessionAlreadyActive
    case pairingApprovalRequired, pairingUnavailable, wrongDevice, wrongADBPort
    case captureConsentRequired, gatewayRejected(String), firstFrameTimeout, invalidStream, transportClosed
    case shellBootstrapRequired
    case testArtifactUnavailable, testArtifactInvalid, stopTimedOut, backendUnavailable
}
