import AndroidRelayCore

enum LocalPairingStep: Equatable, Sendable {
    case checkingDevice, savingPending, enrollingRelay, provisioningPhone, savingPairing, openingCompanion,
        startingRelay
}

enum LocalPairingFailureReason: Equatable, Sendable {
    case busy, unavailable, changedDevice, cancelled, storage, command
    case relayAdmission(RelayAdmissionError)
    case secureConnection(ConnectionEngineError)
}

enum LocalPairingResult: Equatable, Sendable {
    case started(deviceID: String)
    case failed(step: LocalPairingStep, reason: LocalPairingFailureReason, savedDeviceID: String?)

    var savedDeviceID: String? {
        switch self {
        case .started(let deviceID): deviceID
        case .failed(_, _, let deviceID): deviceID
        }
    }
    var didStart: Bool {
        if case .started = self { return true }
        return false
    }
}
