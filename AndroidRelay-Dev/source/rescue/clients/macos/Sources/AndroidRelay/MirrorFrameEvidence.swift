import Foundation

struct MirrorFrameAdmission {
    enum Update { case unchanged, invalidated, awaitPresentedFrame }
    var hasPresentedFrame = false
    private var admitted: Bool
    private var epoch: UInt64
    private var needsFreshReceipt = false

    init(admitted: Bool = true, epoch: UInt64 = 0) {
        self.admitted = admitted
        self.epoch = epoch
    }

    mutating func observe(admitted: Bool, epoch: UInt64) -> Update {
        let invalidated = epoch != self.epoch || (self.admitted && !admitted)
        self.admitted = admitted
        self.epoch = epoch
        if invalidated {
            hasPresentedFrame = false
            needsFreshReceipt = true
        }
        if admitted && needsFreshReceipt {
            needsFreshReceipt = false
            return .awaitPresentedFrame
        }
        return invalidated ? .invalidated : .unchanged
    }
}

@MainActor protocol MirrorFrameEvidenceLaunching: AnyObject {
    func awaitPresentedFrame(
        _ handle: ExternalProcessHandle,
        completion: @escaping @MainActor () -> Void) throws
}

@MainActor protocol MirrorVideoVisibilityLaunching: AnyObject {
    func observeVideoVisibility(
        _ handle: ExternalProcessHandle,
        changed: @escaping @MainActor @Sendable (Bool) -> Void)
}

struct MirrorFrameReceiptParser {
    private var line = Data()
    private var discarding = false
    mutating func append(_ data: Data) -> [String] {
        let prefix = Data("ANDROID_RELAY_FRAME_V1 ".utf8)
        var tokens: [String] = []
        for byte in data {
            if byte == 10 {
                if !discarding, line.count == prefix.count + 16, line.starts(with: prefix) {
                    let token = line.dropFirst(prefix.count)
                    if token.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) {
                        tokens.append(String(decoding: token, as: UTF8.self))
                    }
                }
                line.removeAll(keepingCapacity: true)
                discarding = false
            } else if !discarding {
                if line.count < 256 {
                    line.append(byte)
                } else {
                    line.removeAll(keepingCapacity: true)
                    discarding = true
                }
            }
        }
        return tokens
    }
}
