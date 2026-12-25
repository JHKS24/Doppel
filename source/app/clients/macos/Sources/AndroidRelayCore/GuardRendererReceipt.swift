import Foundation

public struct GuardRendererReceipt: Equatable, Sendable {
    public let token: String
    public let phase: String
    public init?(_ line: String) {
        let fields = line.split(separator: " ", omittingEmptySubsequences: false)
        guard fields.count == 3, fields[0] == "ANDROID_RELAY_GUARD_V1",
            fields[1].utf8.count == 16,
            fields[1].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
            ["held", "black", "content", "expired"].contains(fields[2])
        else { return nil }
        token = String(fields[1])
        phase = String(fields[2])
    }
}

public struct GuardRendererReceiptParser: Sendable {
    private var line = Data()
    private var oversized = false
    public init() {}
    public mutating func append(_ bytes: Data) -> [GuardRendererReceipt] {
        var receipts: [GuardRendererReceipt] = []
        for byte in bytes {
            if byte == 10 {
                if !oversized, let text = String(data: line, encoding: .utf8), let value = GuardRendererReceipt(text) {
                    receipts.append(value)
                }
                line.removeAll(keepingCapacity: true)
                oversized = false
            } else if !oversized {
                if line.count < 512 {
                    line.append(byte)
                } else {
                    oversized = true
                    line.removeAll(keepingCapacity: true)
                }
            }
        }
        return receipts
    }
}
