import Foundation

public enum RelayControlCommand: String, CaseIterable, Codable, Sendable {
    case back, forward, home, recents
    case screenWake, screenSleep
    case volumeDown, volumeUp, volumeMute
    case rotate, rotationGuard
    case phoneAudioForwarding
}

public enum PhoneControlContract {
    public static let capability = "phoneControlV1"
    public static let stateAction = "phoneControlState"
    public static let commandAction = "phoneControl"
}

public struct PhoneControlWireState: Codable, Equatable, Sendable {
    public let availability: [String: String]
    public let interactive: Bool?
    public let revision: String?
    public let rotationGuard: Bool?
    public let rotation: Int?
    public let unlockDisplayWidth: Int?
    public let unlockDisplayHeight: Int?
    public let keyguardLocked: Bool?
    public let unlockReadbackCapabilities: [String]?
    public let accidentalTouchProtection: Bool?
    public let accidentalTouchProtectionSupported: Bool?
    public let volume: Int?
    public let volumeMin: Int?
    public let volumeMax: Int?
    public let muted: Bool?
    public let mediaOutputs: [PhoneMediaOutputDevice]?
    public let mediaRouting: String?
    public let keyboardLanguageTag: String?
    public let keyboardHasKorean: Bool?

    public var observedMediaVolume: PhoneMediaVolumeState? {
        .init(volume: volume, minimum: volumeMin, maximum: volumeMax, muted: muted)
    }

    public var observedKeyguardLocked: Bool? {
        if let keyguardLocked { return keyguardLocked }
        switch availability["home"] {
        case "locked": return true
        case "available": return false
        default: return nil
        }
    }
    public var observedAccidentalTouchProtection: Bool? {
        guard unlockReadbackCapabilities?.contains("accidentalTouchProtectionV1") == true else { return nil }
        if accidentalTouchProtectionSupported == false {
            return accidentalTouchProtection == true ? nil : false
        }
        return accidentalTouchProtection
    }
    public init(
        availability: [String: String],
        interactive: Bool? = nil, revision: String? = nil, rotationGuard: Bool? = nil, keyguardLocked: Bool? = nil,
        unlockReadbackCapabilities: [String]? = nil, accidentalTouchProtection: Bool? = nil,
        accidentalTouchProtectionSupported: Bool? = nil,
        volume: Int? = nil, volumeMin: Int? = nil, volumeMax: Int? = nil, muted: Bool? = nil,
        mediaOutputs: [PhoneMediaOutputDevice]? = nil, mediaRouting: String? = nil,
        keyboardLanguageTag: String? = nil, keyboardHasKorean: Bool? = nil,
        rotation: Int? = nil, unlockDisplayWidth: Int? = nil, unlockDisplayHeight: Int? = nil
    ) {
        self.availability = availability
        self.interactive = interactive
        self.revision = revision
        self.rotationGuard = rotationGuard
        self.rotation = rotation
        self.unlockDisplayWidth = unlockDisplayWidth
        self.unlockDisplayHeight = unlockDisplayHeight
        self.keyguardLocked = keyguardLocked
        self.unlockReadbackCapabilities = unlockReadbackCapabilities
        self.accidentalTouchProtection = accidentalTouchProtection
        self.accidentalTouchProtectionSupported = accidentalTouchProtectionSupported
        self.volume = volume
        self.volumeMin = volumeMin
        self.volumeMax = volumeMax
        self.muted = muted
        self.mediaOutputs = mediaOutputs
        self.mediaRouting = mediaRouting
        self.keyboardLanguageTag = keyboardLanguageTag
        self.keyboardHasKorean = keyboardHasKorean
    }
}

public struct PhoneControlWireReceipt: Codable, Equatable, Sendable {
    public let command: String
    public let outcome: String
    public let availability: String?
    public let interactive: Bool?
    public let requestID: String?
    public let state: PhoneControlWireState?

    public init(
        command: String, outcome: String, availability: String? = nil,
        interactive: Bool? = nil,
        requestID: String? = nil, state: PhoneControlWireState? = nil
    ) {
        self.command = command
        self.outcome = outcome
        self.availability = availability
        self.interactive = interactive
        self.requestID = requestID
        self.state = state
    }
}

public enum RelayControlAvailability: Equatable, Sendable {
    case available
    case offline
    case locked
    case pending
    case permissionRequired
    case unsupported
    case failed(String)

    public var isAvailable: Bool { self == .available }
}

public enum RelayControlOutcome: Equatable, Sendable {
    case done
    case pending
    case blocked(RelayControlAvailability)
}

public struct RelayAdditionalStream: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let availability: RelayControlAvailability
    public init(id: String, title: String, availability: RelayControlAvailability) {
        self.id = id
        self.title = title
        self.availability = availability
    }
}

@MainActor public protocol RelayControlPort: Sendable {
    func currentSnapshot() async -> RelayControlPortSnapshot
    func availability(of command: RelayControlCommand) async -> RelayControlAvailability
    func perform(_ command: RelayControlCommand) async -> RelayControlOutcome
    func additionalStreams() async -> [RelayAdditionalStream]
    func isForwardingPhoneAudio() async -> Bool?
    var confirmedRotationGuard: Bool? { get }
}

public struct RelayControlPortSnapshot: Equatable, Sendable {
    public var controls: RelayControlSnapshot
    public var additionalStreams: [RelayAdditionalStream]
    public var forwardingPhoneAudio: Bool?
    public var phoneMuted: Bool?

    public init(
        controls: RelayControlSnapshot,
        additionalStreams: [RelayAdditionalStream] = [], forwardingPhoneAudio: Bool? = nil,
        phoneMuted: Bool? = nil
    ) {
        self.controls = controls
        self.additionalStreams = additionalStreams
        self.forwardingPhoneAudio = forwardingPhoneAudio
        self.phoneMuted = phoneMuted
    }
}

extension RelayControlPort {
    public var confirmedRotationGuard: Bool? { nil }
    public func currentSnapshot() async -> RelayControlPortSnapshot {
        var value = RelayControlSnapshot.unsupported()
        for command in RelayControlCommand.allCases {
            value = value.updating(command, availability: await availability(of: command))
        }
        return RelayControlPortSnapshot(
            controls: value,
            additionalStreams: await additionalStreams(), forwardingPhoneAudio: await isForwardingPhoneAudio())
    }
}

public struct RelayControlState: Equatable, Sendable {
    public var command: RelayControlCommand
    public var availability: RelayControlAvailability
    public var isPending: Bool
    public init(command: RelayControlCommand, availability: RelayControlAvailability, isPending: Bool = false) {
        self.command = command
        self.availability = availability
        self.isPending = isPending
    }
    public var isEnabled: Bool { availability.isAvailable && !isPending }
}

public struct RelayControlSnapshot: Equatable, Sendable {
    public private(set) var states: [RelayControlCommand: RelayControlState]
    public init(states: [RelayControlCommand: RelayControlState] = [:]) { self.states = states }

    public static func unsupported() -> RelayControlSnapshot {
        RelayControlSnapshot(
            states: Dictionary(
                uniqueKeysWithValues: RelayControlCommand.allCases.map {
                    ($0, RelayControlState(command: $0, availability: .unsupported))
                }))
    }

    public func state(of command: RelayControlCommand) -> RelayControlState {
        states[command] ?? RelayControlState(command: command, availability: .unsupported)
    }

    public func updating(_ command: RelayControlCommand, availability: RelayControlAvailability, pending: Bool = false)
        -> RelayControlSnapshot
    {
        var copy = self
        copy.states[command] = RelayControlState(command: command, availability: availability, isPending: pending)
        return copy
    }

    public func applyingDevice(_ condition: RelayDeviceCondition) -> RelayControlSnapshot {
        var copy = self
        for command in RelayControlCommand.allCases {
            let current = state(of: command)
            guard current.availability != .unsupported, let override = condition.blockingAvailability(for: command)
            else { continue }
            copy.states[command] = RelayControlState(command: command, availability: override)
        }
        return copy
    }
}

public enum RelayDeviceCondition: Equatable, Sendable {
    case ready, offline, locked

    func blockingAvailability(for command: RelayControlCommand) -> RelayControlAvailability? {
        switch self {
        case .ready: nil
        case .offline: .offline
        case .locked: command == .screenWake || command == .screenSleep ? nil : .locked
        }
    }
}
