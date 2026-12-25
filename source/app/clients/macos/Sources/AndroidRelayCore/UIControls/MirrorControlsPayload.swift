import Foundation

extension RelayControlAvailability {
    public var wireName: String {
        switch self {
        case .available: "available"
        case .offline: "offline"
        case .locked: "locked"
        case .pending: "pending"
        case .permissionRequired: "permissionRequired"
        case .unsupported: "unsupported"
        case .failed: "failed"
        }
    }
}

public struct MirrorControlsPresentation: Codable, Equatable, Sendable {
    public struct Mouse: Codable, Equatable, Sendable {
        public var button: Int
        public var action: String
    }
    public var toolbar: String
    public var commands: [String: String]
    public var mouse: [String: Mouse]

    public init(
        layout: MirrorToolbarLayout = .standard, snapshot: RelayControlSnapshot = .unsupported(),
        mapping: MouseButtonMapping = .standard
    ) {
        toolbar = layout.wire
        commands = Dictionary(
            uniqueKeysWithValues: RelayControlCommand.allCases.map {
                (
                    $0.rawValue,
                    snapshot.state(of: $0).isPending ? "pending" : snapshot.state(of: $0).availability.wireName
                )
            })
        mouse = Dictionary(
            uniqueKeysWithValues: MouseSideRole.allCases.map {
                let binding = mapping.binding(for: $0)
                return ($0.rawValue, Mouse(button: binding.buttonNumber, action: binding.action.rawValue))
            })
    }
}
