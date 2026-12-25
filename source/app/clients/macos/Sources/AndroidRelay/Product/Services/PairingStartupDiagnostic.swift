import AndroidRelayCore

struct PairingStartupDiagnostic: Sendable {
    enum Step: Int64, Sendable {
        case root = 1, loginItem, savedDevices, legacyConfiguration, legacyMigration
        case protocolFloors, publication, cleanup, localRoute, internetRoute
    }
    enum Outcome: Int64, Sendable {
        case scheduled = 0, began, ready, empty, mainMissing
        case reauthorizationRequired, invalidRecord, storageUnavailable, cancelled
        case policyDisabled, pairingsPending, authenticationBlocked, alreadyRunning
        case networkUnavailable, helper, incomplete
    }
    let step: Step
    let outcome: Outcome
    var deviceCount: Int = 0
    var mainPresent = false

    var event: V2Diagnostic {
        try! V2Diagnostic(
            category: .lifecycle,
            event: [.reauthorizationRequired, .invalidRecord, .storageUnavailable, .cancelled, .incomplete].contains(
                outcome) ? .failure : .counter,
            code: 8_000_000 + step.rawValue * 100_000 + outcome.rawValue * 1_000
                + Int64(min(499, max(0, deviceCount))) * 2 + (mainPresent ? 1 : 0),
            count: 1, lane: -1, byteCount: 0, lastFailureAgeSeconds: 0)
    }
}

extension ProductDiagnostics {
    func recordStartup(
        _ step: PairingStartupDiagnostic.Step, _ outcome: PairingStartupDiagnostic.Outcome,
        deviceCount: Int = 0, mainPresent: Bool = false
    ) {
        record(
            PairingStartupDiagnostic(
                step: step, outcome: outcome,
                deviceCount: deviceCount, mainPresent: mainPresent
            ).event)
    }

    func recordPairingFailure(_ failure: PairingLoadFailure) {
        recordStartup(
            PairingStartupDiagnostic.Step(rawValue: failure.step.rawValue)!,
            PairingStartupDiagnostic.Outcome(rawValue: failure.reason.rawValue)!)
    }
}
