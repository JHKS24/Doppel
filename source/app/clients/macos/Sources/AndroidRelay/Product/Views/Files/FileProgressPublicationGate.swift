import Foundation

struct FileProgressPublicationGate: Sendable {
    static let minimumInterval: TimeInterval = 0.1
    private var lastBytes: Int64?
    private var lastTime: TimeInterval = 0
    mutating func shouldPublish(
        bytes: Int64, total: Int64? = nil,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        guard bytes >= 0, total.map({ bytes <= $0 }) ?? true,
            lastBytes.map({ bytes > $0 }) ?? true
        else { return false }
        guard lastBytes == nil || bytes == total || now - lastTime >= Self.minimumInterval else { return false }
        lastBytes = bytes
        lastTime = now
        return true
    }
}
