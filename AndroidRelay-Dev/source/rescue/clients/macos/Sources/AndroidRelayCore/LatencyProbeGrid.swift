import Foundation

public struct LatencyProbeMarker: Equatable, Sendable {
    public let nonce: String
    public let sequence: UInt32
    public init(nonce: String, sequence: UInt32) {
        self.nonce = nonce
        self.sequence = sequence
    }
    public static let side = 16
    public static func validNonce(_ value: String) -> Bool {
        value.utf8.count == 32 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    public func bytes() -> [UInt8] {
        guard Self.validNonce(nonce) else { return [] }
        var result: [UInt8] = [0x4c, 0x50]
        let chars = Array(nonce)
        for i in stride(from: 0, to: 32, by: 2) { result.append(UInt8(String(chars[i...i + 1]), radix: 16)!) }
        for shift in [24, 16, 8, 0] { result.append(UInt8(truncatingIfNeeded: sequence >> shift)) }
        let crc = Self.crc(result)
        result.append(UInt8(crc >> 8))
        result.append(UInt8(truncatingIfNeeded: crc))
        return result
    }
    public static func white(row: Int, column: Int, bytes: [UInt8]) -> Bool {
        if row == 0 || row == 15 || column == 0 || column == 15 {
            if row == 0 { return column % 2 == 0 }
            if column == 15 { return row % 3 == 0 }
            if row == 15 { return column % 3 == 1 }
            return row % 2 == 1
        }
        let bit = (row - 1) * 14 + column - 1
        return bit < 192 && bytes.count == 24 && bytes[bit / 8] & (1 << (7 - bit % 8)) != 0
    }
    public static func detect(width: Int, height: Int, luma: (Int, Int) -> UInt8?) -> Self? {
        guard width >= 160, height >= 160 else { return nil }
        var bytes = [UInt8](repeating: 0, count: 24)
        for row in 0..<16 {
            for column in 0..<16 {
                let x = Int(Double(width) * (0.1 + 0.8 * (Double(column) + 0.5) / 16))
                let y = Int(Double(height) * (0.1 + 0.8 * (Double(row) + 0.5) / 16))
                var total = 0
                for dy in -1...1 {
                    for dx in -1...1 {
                        guard let sample = luma(x + dx, y + dy) else { return nil }
                        total += Int(sample)
                    }
                }
                let level = total / 9
                guard level <= 72 || level >= 184 else { return nil }
                let white = level >= 184
                if row == 0 || row == 15 || column == 0 || column == 15 {
                    guard white == Self.white(row: row, column: column, bytes: []) else { return nil }
                } else {
                    let bit = (row - 1) * 14 + column - 1
                    if bit >= 192 {
                        guard !white else { return nil }
                    } else if white {
                        bytes[bit / 8] |= 1 << (7 - bit % 8)
                    }
                }
            }
        }
        guard bytes[0...1] == [0x4c, 0x50],
            crc(Array(bytes.prefix(22))) == ((UInt16(bytes[22]) << 8) | UInt16(bytes[23]))
        else { return nil }
        let nonce = bytes[2..<18].map { String(format: "%02x", $0) }.joined()
        let sequence = bytes[18..<22].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return .init(nonce: nonce, sequence: sequence)
    }
    private static func crc(_ bytes: [UInt8]) -> UInt16 {
        var result: UInt16 = 0xffff
        for byte in bytes {
            result ^= UInt16(byte) << 8
            for _ in 0..<8 { result = result & 0x8000 != 0 ? (result &<< 1) ^ 0x1021 : result &<< 1 }
        }
        return result
    }
}

public enum LatencyProbeScene: String, Sendable, CaseIterable {
    case moving, still, uiMotion
    public var animates: Bool { self != .still }
}

public struct LatencyProbeStartReply: Decodable, Sendable {
    public let deviceID: String
    public let nonce: String
    public let sequence: String
    public let pattern: String
    public let outcome: String
    public let motion: Bool?
    public let scene: String?
    public let visible: Bool?
    public func validate(deviceID: String, nonce: String, motion: Bool? = nil, scene: LatencyProbeScene? = nil) throws {
        guard self.deviceID == deviceID, self.nonce == nonce, Self.valid(nonce), sequence == "0",
            pattern == "latencyGridV1", outcome == "dispatched"
        else { throw V2Error.invalid }
        if let motion { guard self.motion == motion else { throw V2Error.invalid } }
        if let scene {
            guard self.scene == scene.rawValue, self.motion == scene.animates else { throw V2Error.invalid }
        }
    }
    private static func valid(_ value: String) -> Bool { LatencyProbeMarker.validNonce(value) }
}
