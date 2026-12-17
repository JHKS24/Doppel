import AndroidRelayCore
import Foundation

struct RelayControlFeedback: Equatable, Sendable {
    let command: RelayControlCommand
    let outcome: RelayControlOutcome
    let milliseconds: Int
}

@MainActor final class RelayControlSurfaceModel: ObservableObject {
    @Published private(set) var snapshot = RelayControlSnapshot.unsupported()
    @Published private(set) var additionalStreams: [RelayAdditionalStream] = []
    @Published private(set) var forwardingPhoneAudio: Bool?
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

    func refresh() async {
        refreshRevision += 1
        let readRevision = refreshRevision
        let token = generation
        guard let port else {
            snapshot = .unsupported()
            additionalStreams = []
            forwardingPhoneAudio = nil
            phoneMuted = nil
            onChange?()
            return
        }
        let next = await port.currentSnapshot()
        guard token == generation, readRevision == refreshRevision, !Task.isCancelled else { return }
        snapshot = next.controls
        additionalStreams = next.additionalStreams
        forwardingPhoneAudio = next.forwardingPhoneAudio
        phoneMuted = device == .offline ? nil : next.phoneMuted
        onChange?()
    }

    @discardableResult func perform(_ command: RelayControlCommand) async -> RelayControlOutcome {
        guard let port else {
            let outcome = RelayControlOutcome.blocked(.unsupported)
            feedback = .init(command: command, outcome: outcome, milliseconds: 0)
            onChange?()
            return outcome
        }
        let current = state(of: command)
        guard current.isEnabled else {
            let outcome = RelayControlOutcome.blocked(current.availability)
            feedback = .init(command: command, outcome: outcome, milliseconds: 0)
            onChange?()
            return outcome
        }
        refreshRevision += 1
        snapshot = snapshot.updating(command, availability: current.availability, pending: true)
        onChange?()
        let token = generation
        let startedAt = clock()
        let outcome = await port.perform(command)
        guard token == generation, !Task.isCancelled else { return .blocked(.offline) }
        let elapsed = max(0, Int(((clock() - startedAt) * 1_000).rounded()))
        feedback = .init(command: command, outcome: outcome, milliseconds: elapsed)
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
