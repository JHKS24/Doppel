import Foundation

public enum PhoneLinkCapability: String, CaseIterable, Codable, Identifiable, Sendable {
    case deviceStatus
    case screen
    case remoteInput
    case notifications
    case messages
    case calls
    case contacts
    case photos
    case files
    case clipboard
    case media
    case hotspot
    case multipleApps

    public var id: String { rawValue }
}
