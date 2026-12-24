import Foundation

public enum MouseButtonAction: String, CaseIterable, Codable, Sendable {
    case none, back, home, recents
    case volumeUp, volumeDown, volumeMute
    case wakePower

    public var command: RelayControlCommand? {
        switch self {
        case .none: nil
        case .back: .back
        case .home: .home
        case .recents: .recents
        case .volumeUp: .volumeUp
        case .volumeDown: .volumeDown
        case .volumeMute: .volumeMute
        case .wakePower: .screenWake
        }
    }
    public var needsCapability: Bool {
        switch self {
        case .wakePower: true
        default: false
        }
    }
}

public enum MouseSideRole: String, CaseIterable, Codable, Sendable { case back, forward }

public struct MouseButtonBinding: Equatable, Codable, Sendable {
    public var buttonNumber: Int
    public var action: MouseButtonAction
    public init(buttonNumber: Int, action: MouseButtonAction) {
        self.buttonNumber = buttonNumber
        self.action = action
    }
}

public enum MouseButtonCaptureError: Error, Equatable, Sendable {
    case reservedButton
    case outOfRange
}

public struct MouseButtonMapping: Equatable, Sendable {
    public static let firstMappableButton = 3
    public static let lastMappableButton = 31
    public static let standard = MouseButtonMapping(
        back: MouseButtonBinding(buttonNumber: 3, action: .back),
        forward: MouseButtonBinding(buttonNumber: 4, action: .recents))
    public private(set) var back: MouseButtonBinding
    public private(set) var forward: MouseButtonBinding

    public init(back: MouseButtonBinding, forward: MouseButtonBinding) {
        self.back = Self.valid(back) ? back : Self.standard.back
        self.forward = Self.valid(forward) ? forward : Self.standard.forward
    }
    private static func valid(_ binding: MouseButtonBinding) -> Bool {
        (firstMappableButton...lastMappableButton).contains(binding.buttonNumber)
    }

    public static func validate(buttonNumber: Int) throws {
        guard buttonNumber >= 0 else { throw MouseButtonCaptureError.outOfRange }
        guard buttonNumber >= firstMappableButton else { throw MouseButtonCaptureError.reservedButton }
        guard buttonNumber <= lastMappableButton else { throw MouseButtonCaptureError.outOfRange }
    }

    public func binding(for role: MouseSideRole) -> MouseButtonBinding { role == .back ? back : forward }

    public func capturing(buttonNumber: Int, for role: MouseSideRole) throws -> MouseButtonMapping {
        try Self.validate(buttonNumber: buttonNumber)
        return setting(role) { $0.buttonNumber = buttonNumber }
    }
    public func choosing(_ action: MouseButtonAction, for role: MouseSideRole) -> MouseButtonMapping {
        setting(role) { $0.action = action }
    }
    public func clearing(_ role: MouseSideRole) -> MouseButtonMapping { choosing(.none, for: role) }

    private func setting(_ role: MouseSideRole, _ change: (inout MouseButtonBinding) -> Void) -> MouseButtonMapping {
        var copy = self
        if role == .back { change(&copy.back) } else { change(&copy.forward) }
        return copy
    }

    public var conflict: Bool {
        back.buttonNumber == forward.buttonNumber && back.action != .none && forward.action != .none
    }

    public func action(forButton number: Int, mirrorWindowFocused: Bool) -> MouseButtonAction {
        guard mirrorWindowFocused, number >= Self.firstMappableButton else { return .none }
        if back.buttonNumber == number, back.action != .none { return back.action }
        if forward.buttonNumber == number, forward.action != .none { return forward.action }
        return .none
    }
}

public struct MouseButtonMappingStore {
    static let key = "androidRelay.mirror.mouseMapping.v1"
    private let defaults: UserDefaults
    public init(defaults: UserDefaults) { self.defaults = defaults }

    public func load() -> MouseButtonMapping {
        guard let saved = defaults.dictionary(forKey: Self.key) else { return .standard }
        func binding(_ role: MouseSideRole) -> MouseButtonBinding {
            guard let value = saved[role.rawValue] as? [String: Any], let number = value["button"] as? Int,
                let saved = value["action"] as? String,
                (MouseButtonMapping.firstMappableButton...MouseButtonMapping.lastMappableButton).contains(number)
            else { return MouseButtonMapping.standard.binding(for: role) }
            let action =
                MouseButtonAction(rawValue: saved)
                ?? (saved == "forward" && role == .forward ? MouseButtonMapping.standard.forward.action : .none)
            return MouseButtonBinding(buttonNumber: number, action: action)
        }
        return MouseButtonMapping(back: binding(.back), forward: binding(.forward))
    }
    public func save(_ mapping: MouseButtonMapping) {
        func value(_ b: MouseButtonBinding) -> [String: Any] {
            ["button": b.buttonNumber, "action": b.action.rawValue]
        }
        defaults.set(["back": value(mapping.back), "forward": value(mapping.forward)], forKey: Self.key)
    }
    public func reset() { defaults.removeObject(forKey: Self.key) }
}
