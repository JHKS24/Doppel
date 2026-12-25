import Foundation

public enum ProductConnectionMessage: String, Codable, Sendable {
    case directNotConnected, noSharedClipboard

    public func content(identity: RelayIdentity = .current) -> LocalizedContent {
        switch self {
        case .directNotConnected: "\(identity.name) Direct가 연결되지 않았어요."
        case .noSharedClipboard: "폰에서 \(identity.name)로 보낸 텍스트가 없어요."
        }
    }

    static func legacyContent(_ value: LocalizedContent) -> LocalizedContent? {
        guard value.arguments.isEmpty else { return nil }
        switch value.key {
        case "Android Relay Direct가 연결되지 않았어요.": return directNotConnected.content()
        case "폰에서 Android Relay로 보낸 텍스트가 없어요.": return noSharedClipboard.content()
        default: return nil
        }
    }
}
