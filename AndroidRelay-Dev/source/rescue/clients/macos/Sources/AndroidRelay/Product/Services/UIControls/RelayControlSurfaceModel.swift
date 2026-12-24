import AndroidRelayCore
import Foundation

struct RelayControlFeedback: Equatable, Sendable {
    let command: RelayControlCommand
    let outcome: RelayControlOutcome
    let milliseconds: Int
    var rotationGuard: Bool?
}

@MainActor final class RelayControlSurfaceModel: ObservableObject {
    @Published private(set) var snapshot = RelayControlSnapshot.unsupported()
    @Published private(set) var additionalStreams: [RelayAdditionalStream] = []
    @Published private(set) var phoneMuted: Bool?
    @Published private(set) var feedback: RelayControlFeedback?
    @Published var device: RelayDeviceCondition = .offline {
        didSet {
            guard device != oldValue else { return }
            generation = UUID()
            feedback = nil
            phoneMuted = nil
            onChange?()
        }
    }
    var onChange: (() -> Void)?
    private let port: (any RelayControlPort)?
    private let clock: () -> TimeInterval
    private var generation = UUID()
    private var refreshRevision = 0

    init(
        port: (any RelayControlPort)? = nil,
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.port = port
        self.clock = clock
    }

    var hasBackend: Bool { port != nil }
    var effective: RelayControlSnapshot { snapshot.applyingDevice(device) }
    func state(of command: RelayControlCommand) -> RelayControlState { effective.state(of: command) }
    func volumeEnabled(_ command: RelayControlCommand, phone: PhoneControlCoordinator) -> Bool {
        !phone.isChangingMediaVolume && state(of: command).isEnabled
    }
    func reported(_ command: RelayControlCommand) -> RelayControlAvailability {
        let now = state(of: command).availability
        guard now.isAvailable, let feedback, feedback.command == command,
            case .blocked(.failed(let code)) = feedback.outcome
        else { return now }
        return .failed(code)
    }

    func refresh() async {
        refreshRevision += 1
        let readRevision = refreshRevision
        let token = generation
        guard let port else {
            snapshot = .unsupported()
            additionalStreams = []
            phoneMuted = nil
            onChange?()
            return
        }
        let next = await port.currentSnapshot()
        guard token == generation, readRevision == refreshRevision, !Task.isCancelled else { return }
        if snapshot != next.controls { snapshot = next.controls }
        if additionalStreams != next.additionalStreams { additionalStreams = next.additionalStreams }
        let muted = device == .offline ? nil : next.phoneMuted
        if phoneMuted != muted { phoneMuted = muted }
        onChange?()
    }

    @discardableResult func perform(
        _ command: RelayControlCommand,
        report: ((RelayControlFeedback) -> Void)? = nil
    ) async -> RelayControlOutcome {
        func publish(_ outcome: RelayControlOutcome, milliseconds: Int = 0) {
            let receipt = RelayControlFeedback(
                command: command, outcome: outcome, milliseconds: milliseconds,
                rotationGuard: command == .rotationGuard ? port?.confirmedRotationGuard : nil)
            feedback = receipt
            report?(receipt)
        }
        guard let port else {
            let outcome = RelayControlOutcome.blocked(.unsupported)
            publish(outcome)
            onChange?()
            return outcome
        }
        let current = state(of: command)
        guard current.isEnabled else {
            let outcome = RelayControlOutcome.blocked(current.availability)
            publish(outcome)
            onChange?()
            return outcome
        }
        refreshRevision += 1
        let volume: [RelayControlCommand] = [.volumeDown, .volumeUp, .volumeMute]
        for sibling in volume.contains(command) ? volume : [command] {
            snapshot = snapshot.updating(sibling, availability: state(of: sibling).availability, pending: true)
        }
        onChange?()
        let token = generation
        let startedAt = clock()
        let outcome = await port.perform(command)
        guard token == generation, !Task.isCancelled else { return .blocked(.offline) }
        let elapsed = max(0, Int(((clock() - startedAt) * 1_000).rounded()))
        publish(outcome, milliseconds: elapsed)
        RelayRuntimeMetrics.shared.record("phoneControl.completionMilliseconds", maximum: Double(elapsed))
        switch outcome {
        case .done:
            snapshot = snapshot.updating(command, availability: current.availability)
        case .pending:
            snapshot = snapshot.updating(command, availability: .pending, pending: true)
        case .blocked(let reason):
            snapshot = snapshot.updating(command, availability: reason)
        }
        onChange?()
        await refresh()
        return outcome
    }
}
