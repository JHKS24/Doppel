import Foundation

public struct PhoneMediaOutputDevice: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let kind: String
    public init(id: String, name: String, kind: String) {
        self.id = id
        self.name = name
        self.kind = kind
    }
}

public struct PhoneMediaVolumeState: Equatable, Sendable {
    public let volume: Int
    public let minimum: Int
    public let maximum: Int
    public let muted: Bool
    public var fraction: Double {
        Double(volume - minimum) / Double(maximum - minimum)
    }
    public init?(volume: Int?, minimum: Int?, maximum: Int?, muted: Bool?) {
        guard let volume, let maximum, let muted else { return nil }
        let minimum = minimum ?? 0
        guard minimum >= 0, maximum > minimum, (minimum...maximum).contains(volume) else { return nil }
        self.volume = volume
        self.minimum = minimum
        self.maximum = maximum
        self.muted = muted
    }
    public func confirms(_ command: RelayControlCommand, after previous: Self) -> Bool {
        guard minimum == previous.minimum, maximum == previous.maximum else { return false }
        switch command {
        case .volumeMute: return muted != previous.muted || (muted && volume == minimum && previous.volume == minimum)
        case .volumeDown: return volume < previous.volume || (volume == minimum && previous.volume == minimum)
        case .volumeUp:
            return volume > previous.volume || (previous.muted && !muted)
                || (volume == maximum && previous.volume == maximum)
        default: return false
        }
    }
}
