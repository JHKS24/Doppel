import AndroidRelayCore
import Foundation

struct GatewayLargeClipboard {
    let text: String
    let paste: Bool
    init(_ frame: Data) throws {
        guard frame.count > 14, frame.first == 9, frame.count <= ProtocolLimits.maxClipboardBytes,
            frame[9] <= 1,
            frame[1..<9].allSatisfy({ $0 == 0 }),
            frame[10..<14].reduce(0, { ($0 << 8) | Int($1) }) == frame.count - 14,
            let text = String(data: frame.dropFirst(14), encoding: .utf8)
        else { throw V2Error.invalid }
        self.text = text
        paste = frame[9] != 0
    }
    static var pasteKeys: [Data] {
        [UInt8(0), 1].map { action in
            Data([0, action, 0, 0, 1, 23]) + Data(repeating: 0, count: 8)
        }
    }
}
