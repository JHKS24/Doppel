import Foundation

struct ClipboardImageSendTarget: Equatable, Sendable {
    let deviceID: String
    let identityEpoch: Int
    let generation: UUID
}

enum ClipboardImageSendResult: Equatable, Sendable {
    case sent, noImage, failed
}
