import AndroidRelayCore
import Combine
import Foundation

struct PhoneControlScope: Equatable, Sendable {
    let deviceID: String
    let identityEpoch: Int
    let route: String
    let screenPermitted: Bool
    let audioAvailable: Bool
    let sessionID: UUID?
    init(
        deviceID: String, identityEpoch: Int, route: String, screenPermitted: Bool,
        audioAvailable: Bool, sessionID: UUID? = nil
    ) {
        self.deviceID = deviceID
        self.identityEpoch = identityEpoch
        self.route = route
        self.screenPermitted = screenPermitted
        self.audioAvailable = audioAvailable
        self.sessionID = sessionID
    }
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.deviceID == rhs.deviceID && lhs.identityEpoch == rhs.identityEpoch
            && lhs.screenPermitted == rhs.screenPermitted && lhs.audioAvailable == rhs.audioAvailable
            && lhs.sessionID == rhs.sessionID && (lhs.sessionID != nil || lhs.route == rhs.route)
    }
}

@MainActor final class PhoneControlCoordinator: ObservableObject, RelayControlPort {
    typealias Scope = () -> PhoneControlScope?
    typealias Fetch = @MainActor (PhoneControlScope) async throws -> PhoneControlWireState
    typealias Execute =
        @MainActor (PhoneControlScope, RelayControlCommand, String) async throws -> PhoneControlWireReceipt
    typealias Wake = @MainActor (PhoneControlScope) async throws -> PhoneWakeOutcome
    typealias AudioState = () -> Bool?
    typealias ToggleAudio = (PhoneControlScope) -> RelayControlOutcome

    private let scope: Scope
    private let fetch: Fetch
    private let execute: Execute
    private let wake: Wake
    private let audioState: AudioState
    private let toggleAudio: ToggleAudio
    private let audioRequested: () -> Bool
    private let stopAudio: () -> Void
    private let now: () -> Date
    private var cached: (scope: PhoneControlScope, at: Date, state: PhoneControlWireState)?
    private var refreshGeneration = UUID()
    private var reading: (scope: PhoneControlScope, generation: UUID, task: Task<PhoneControlWireState, Error>)?
    @Published private(set) var mediaState: PhoneControlWireState?
    private struct MediaVolumeOperation: Equatable {
        let id = UUID()
        let scope: PhoneControlScope
    }
    @Published private var mediaVolumeOperation: MediaVolumeOperation?
    @Published private var mediaVolumeFeedback: (scope: PhoneControlScope, outcome: RelayControlOutcome)?
    var isChangingMediaVolume: Bool {
        guard let operation = mediaVolumeOperation else { return false }
        return operation.scope == scope()
    }
    var mediaVolumeOutcome: RelayControlOutcome? {
        guard let feedback = mediaVolumeFeedback, feedback.scope == scope() else { return nil }
        return feedback.outcome
    }

    var confirmedMediaVolume: PhoneMediaVolumeState? { freshMediaState?.observedMediaVolume }
    var connectedMediaOutputs: [PhoneMediaOutputDevice]? { freshMediaState?.mediaOutputs }
    private var freshMediaState: PhoneControlWireState? {
        guard let cached, cached.scope == scope(),
            now().timeIntervalSince(cached.at) < 2
        else { return nil }
        return mediaState
    }

    private func readState(_ expected: PhoneControlScope) async throws -> PhoneControlWireState {
        if let cached, cached.scope == expected, now().timeIntervalSince(cached.at) < 0.4 { return cached.state }
        if let reading, reading.scope != expected { invalidate() }
        let token = refreshGeneration
        let work: Task<PhoneControlWireState, Error>
        if let reading, reading.scope == expected, reading.generation == token {
            work = reading.task
        } else {
            work = Task { try await fetch(expected) }
            reading = (expected, token, work)
        }
        do {
            let state = try await work.value
            guard scope() == expected else { throw ProductError.changedDevice }
            if token == refreshGeneration {
                reading = nil
                cached = (expected, now(), state)
                mediaState = state
            }
            return state
        } catch {
            if token == refreshGeneration {
                reading = nil
                cached = nil
                mediaState = nil
            }
            throw error
        }
    }

    init(
        scope: @escaping Scope, fetch: @escaping Fetch, execute: @escaping Execute,
        wake: @escaping Wake, audioState: @escaping AudioState,
        toggleAudio: @escaping ToggleAudio, now: @escaping () -> Date = Date.init,
        audioRequested: @escaping () -> Bool = { false }, stopAudio: @escaping () -> Void = {}
    ) {
        self.scope = scope
        self.fetch = fetch
        self.execute = execute
        self.wake = wake
        self.audioState = audioState
        self.toggleAudio = toggleAudio
        self.audioRequested = audioRequested
        self.stopAudio = stopAudio
        self.now = now
    }

    convenience init(service: ProductService, audio: AudioSharingController) {
        self.init(
            scope: {
                guard service.isConnected, let deviceID = service.mainDeviceID,
                    service.status?.deviceID == deviceID
                else { return nil }
                return PhoneControlScope(
                    deviceID: deviceID, identityEpoch: service.identityEpoch,
                    route: "\(service.activeTransport)/\(String(describing: service.screenRoute))",
                    screenPermitted: service.allows(.screen), audioAvailable: service.playbackRoute != nil,
                    sessionID: service.session?.owner)
            },
            fetch: { value in
                try await service.request(
                    PhoneControlContract.stateAction, feature: nil,
                    target: value.deviceID, as: PhoneControlWireState.self)
            },
            execute: { value, command, requestID in
                try await service.request(
                    PhoneControlContract.commandAction,
                    parameters: ["command": command.rawValue],
                    feature: [.volumeDown, .volumeUp, .volumeMute].contains(command) ? nil : .screen,
                    target: value.deviceID, requestID: requestID, as: PhoneControlWireReceipt.self)
            },
            wake: { value in
                guard service.mainDeviceID == value.deviceID else { throw ProductError.changedDevice }
                return try await service.wakeDisplay()
            },
            audioState: {
                switch audio.state {
                case .sharing: true
                case .off, .failed: false
                case .connecting: nil
                }
            },
            toggleAudio: { value in
                if audio.isRequested {
                    audio.stop()
                    return .done
                }
                guard value.screenPermitted, value.audioAvailable,
                    service.mainDeviceID == value.deviceID, let route = service.playbackRoute
                else {
                    return .blocked(.offline)
                }
                audio.start(
                    deviceID: value.deviceID, route: route,
                    captureMode: service.preferences.policy.audioCaptureMode)
                return .pending
            }, audioRequested: { audio.isRequested }, stopAudio: { audio.stop() })
    }

    func keyboardLanguage(for device: String) -> (language: KeyboardLanguage, at: Date)? {
        guard let cached, cached.scope.deviceID == device, cached.scope == scope(),
            cached.scope.screenPermitted, cached.state.keyboardHasKorean == true
        else { return nil }
        return KeyboardLanguage.phone(cached.state.keyboardLanguageTag).map { ($0, cached.at) }
    }

    var confirmedRotationGuard: Bool? {
        guard let cached, cached.scope == scope(), now().timeIntervalSince(cached.at) < 0.4 else { return nil }
        return cached.state.rotationGuard
    }

    var deviceID: String? { scope()?.deviceID }

    func statusChanged() {
        let current = scope()
        if let operation = mediaVolumeOperation, operation.scope != current {
            invalidate()
            return
        }
        if let feedback = mediaVolumeFeedback, feedback.scope != current {
            invalidate()
            return
        }
        if mediaVolumeOperation == nil { invalidateReadback() }
    }

    func invalidate() {
        mediaVolumeOperation = nil
        mediaVolumeFeedback = nil
        invalidateReadback()
    }

    private func invalidateReadback() {
        refreshGeneration = UUID()
        cached = nil
        mediaState = nil
        reading = nil
    }

    func currentSnapshot() async -> RelayControlPortSnapshot {
        guard let expected = scope() else {
            invalidate()
            return RelayControlPortSnapshot(
                controls: localAudioAvailability(Self.filled(.offline)),
                forwardingPhoneAudio: audioState())
        }

        let remote: PhoneControlWireState
        do {
            remote = try await readState(expected)
        } catch {
            guard scope() == expected else {
                return RelayControlPortSnapshot(
                    controls: localAudioAvailability(Self.filled(.offline)),
                    forwardingPhoneAudio: audioState())
            }
            let failed = Self.overlayLocalControls(Self.filled(Self.availability(for: error)), scope: expected)
            return RelayControlPortSnapshot(
                controls: localAudioAvailability(failed), forwardingPhoneAudio: audioState())
        }

        var controls = RelayControlSnapshot.unsupported()
        for command in RelayControlCommand.allCases {
            controls = controls.updating(
                command,
                availability: Self.decode(remote.availability[command.rawValue]))
        }
        controls = Self.overlayLocalControls(controls, scope: expected)
        if isChangingMediaVolume {
            for command in [RelayControlCommand.volumeDown, .volumeUp, .volumeMute] {
                controls = controls.updating(
                    command, availability: controls.state(of: command).availability, pending: true)
            }
        }
        return RelayControlPortSnapshot(
            controls: localAudioAvailability(controls),
            additionalStreams: [], forwardingPhoneAudio: audioState(),
            phoneMuted: remote.observedMediaVolume?.muted)
    }

    func availability(of command: RelayControlCommand) async -> RelayControlAvailability {
        await currentSnapshot().controls.state(of: command).availability
    }

    func additionalStreams() async -> [RelayAdditionalStream] { await currentSnapshot().additionalStreams }
    func isForwardingPhoneAudio() async -> Bool? { audioState() }

    func perform(_ command: RelayControlCommand) async -> RelayControlOutcome {
        if command == .phoneAudioForwarding, audioRequested() {
            stopAudio()
            return .done
        }
        if [.volumeDown, .volumeUp, .volumeMute].contains(command) {
            return await performMediaVolume(command)
        }
        guard let expected = scope() else { return .blocked(.offline) }
        let availability =
            [.screenWake, .phoneAudioForwarding].contains(command)
            ? Self.overlayLocalControls(Self.filled(.offline), scope: expected).state(of: command).availability
            : await currentSnapshot().controls.state(of: command).availability
        guard availability.isAvailable else { return .blocked(availability) }

        switch command {
        case .screenWake:
            do {
                let result = try await wake(expected)
                guard scope() == expected else { return .blocked(.offline) }
                switch result {
                case .confirmed: return .done
                case .requested: return .pending
                case .failed(let failure): return .blocked(Self.availability(for: failure))
                }
            } catch { return .blocked(Self.availability(for: error)) }
        case .phoneAudioForwarding:
            guard scope() == expected else { return .blocked(.offline) }
            return toggleAudio(expected)
        default:
            let requestID = UUID().uuidString.lowercased()
            do {
                let receipt = try await execute(expected, command, requestID)
                guard scope() == expected else { return .blocked(.offline) }
                guard receipt.command == command.rawValue,
                    receipt.requestID == nil || receipt.requestID == requestID
                else {
                    return .blocked(.failed("invalid-receipt"))
                }
                statusChanged()
                if let actual = receipt.state {
                    cached = (expected, now(), actual)
                    mediaState = actual
                }
                switch receipt.outcome {
                case "done", "confirmed", "accepted": return .done
                case "pending", "requested", "dispatched": return .pending
                default: return .blocked(Self.decode(receipt.availability))
                }
            } catch {
                statusChanged()
                return .blocked(Self.availability(for: error))
            }
        }
    }

    private func performMediaVolume(_ command: RelayControlCommand) async -> RelayControlOutcome {
        guard let expected = scope() else {
            invalidate()
            return .blocked(.offline)
        }
        guard !isChangingMediaVolume else { return .blocked(.pending) }
        if let reading, reading.scope != expected { invalidate() }
        let operation = MediaVolumeOperation(scope: expected)
        mediaVolumeOperation = operation
        mediaVolumeFeedback = (expected, .pending)
        let outcome = await changeMediaVolume(command, operation: operation)
        guard isCurrentMediaVolumeOperation(operation) else { return .blocked(.offline) }
        mediaVolumeFeedback = (expected, outcome)
        mediaVolumeOperation = nil
        return outcome
    }

    private func isCurrentMediaVolumeOperation(_ operation: MediaVolumeOperation) -> Bool {
        mediaVolumeOperation == operation && scope() == operation.scope
    }

    private func changeMediaVolume(
        _ command: RelayControlCommand,
        operation: MediaVolumeOperation
    ) async -> RelayControlOutcome {
        let expected = operation.scope
        let availability = await currentSnapshot().controls.state(of: command).availability
        guard isCurrentMediaVolumeOperation(operation) else { return .blocked(.offline) }
        guard availability.isAvailable else { return .blocked(availability) }
        guard let previous = confirmedMediaVolume else { return .blocked(.unsupported) }
        let requestID = UUID().uuidString.lowercased()
        do {
            let receipt = try await execute(expected, command, requestID)
            guard isCurrentMediaVolumeOperation(operation) else { return .blocked(.offline) }
            guard receipt.command == command.rawValue,
                receipt.requestID == nil || receipt.requestID == requestID
            else {
                invalidateReadback()
                return .blocked(.failed("invalid-receipt"))
            }
            guard ["done", "confirmed", "accepted", "pending", "requested", "dispatched"].contains(receipt.outcome)
            else {
                invalidateReadback()
                return .blocked(Self.decode(receipt.availability))
            }
            if let actual = receipt.state, let volume = actual.observedMediaVolume,
                volume.confirms(command, after: previous)
            {
                cached = (expected, now(), actual)
                mediaState = actual
                return .done
            }
            for attempt in 0..<5 {
                if attempt > 0 { try await Task.sleep(for: .milliseconds(150)) }
                guard isCurrentMediaVolumeOperation(operation) else { return .blocked(.offline) }
                invalidateReadback()
                let actual = try await readState(expected)
                guard isCurrentMediaVolumeOperation(operation) else { return .blocked(.offline) }
                if let volume = actual.observedMediaVolume, volume.confirms(command, after: previous) { return .done }
            }
            return .blocked(.failed("volume-not-confirmed"))
        } catch {
            guard isCurrentMediaVolumeOperation(operation) else { return .blocked(.offline) }
            invalidateReadback()
            return .blocked(Self.availability(for: error))
        }
    }

    private static func overlayLocalControls(
        _ original: RelayControlSnapshot,
        scope: PhoneControlScope
    ) -> RelayControlSnapshot {
        guard scope.screenPermitted else {
            return RelayControlCommand.allCases.filter { ![.volumeDown, .volumeUp, .volumeMute].contains($0) }
                .reduce(original) { $0.updating($1, availability: .permissionRequired) }
        }
        var value = original.updating(.screenWake, availability: .available)
        value = value.updating(
            .phoneAudioForwarding,
            availability: scope.audioAvailable ? .available : .unsupported)
        return value
    }

    private func localAudioAvailability(_ controls: RelayControlSnapshot) -> RelayControlSnapshot {
        audioRequested() ? controls.updating(.phoneAudioForwarding, availability: .available) : controls
    }

    private static func filled(_ availability: RelayControlAvailability) -> RelayControlSnapshot {
        RelayControlCommand.allCases.reduce(.unsupported()) {
            $0.updating($1, availability: availability)
        }
    }

    private static func decode(_ raw: String?) -> RelayControlAvailability {
        switch raw {
        case "available": .available
        case "offline": .offline
        case "locked": .locked
        case "pending": .pending
        case "permissionRequired", "permission_required", "permission": .permissionRequired
        case "failed": .failed("phone")
        default: .unsupported
        }
    }

    private static func availability(for error: Error) -> RelayControlAvailability {
        if error is CancellationError { return .offline }
        if case ProductError.notConnected = error { return .offline }
        if case ProductError.changedDevice = error { return .offline }
        if case V2Error.capabilityRequired = error { return .unsupported }
        if case ProductError.remote(let code) = error {
            switch code {
            case "permission", "permission_required": return .permissionRequired
            case "unsupported", "unsupported_operation", "capability_required", "disabled": return .unsupported
            case "locked": return .locked
            default: return .failed(code)
            }
        }
        return .failed("transport")
    }

    private static func availability(for failure: ScreenOperationFailure) -> RelayControlAvailability {
        switch failure {
        case .notConnected, .deviceChanged, .cancelled: .offline
        case .capabilityRequired, .phoneUpdateRequired: .unsupported
        case .gateway(.rejected(.permission)): .permissionRequired
        default: .failed("wake")
        }
    }
}
