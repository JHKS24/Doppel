import Foundation

public enum V2Error: Error, Equatable, Sendable {
    case invalid, unsupportedVersion, capabilityRequired, authentication, replay
    case handshakeRequired, handshakeTimeout, rekeyRequired, closed, size
    case downgradeRefused, updatePhone, expired, busy, sourceChanged
}

func v2Require(_ condition: Bool) throws { if !condition { throw V2Error.invalid } }

public protocol V2Wire: Codable, Sendable { func validate() throws }

public enum V2JSONValue: Codable, Equatable, Sendable {
    case null, bool(Bool), integer(Int64), number(Double), string(String)
    case array([V2JSONValue]), object([String: V2JSONValue])
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let v = try? c.decode(Bool.self) {
            self = .bool(v)
        } else if let v = try? c.decode(Int64.self) {
            self = .integer(v)
        } else if let v = try? c.decode(Double.self), v.isFinite {
            self = .number(v)
        } else if let v = try? c.decode(String.self) {
            self = .string(v)
        } else if let v = try? c.decode([V2JSONValue].self) {
            self = .array(v)
        } else {
            self = .object(try c.decode([String: V2JSONValue].self))
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .integer(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }
}

public enum V2JSON {
    public static let maximumBytes = 737_280
    public static func decode<T: V2Wire>(_ type: T.Type, from data: Data) throws -> T {
        guard data.count <= maximumBytes else { throw V2Error.size }
        try checkStructure(data)
        let value = try JSONDecoder().decode(type, from: data)
        try value.validate()
        return value
    }
    public static func encode<T: V2Wire>(_ value: T) throws -> Data {
        try value.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(value)
        guard bytes.count <= maximumBytes else { throw V2Error.size }
        try checkStructure(bytes, rejectDuplicateKeys: false)
        return bytes
    }
    private static func checkStructure(_ data: Data, rejectDuplicateKeys: Bool = true) throws {
        let bytes = [UInt8](data)
        let keyDecoder = JSONDecoder()
        var keys: [Set<String>?] = []
        var inString = false
        var escape = false
        var escaped = false
        var start = 0
        var i = 0
        while i < bytes.count {
            let b = bytes[i]
            if inString {
                if escape {
                    escape = false
                } else if b == 92 {
                    escape = true
                    escaped = true
                } else if b == 34 {
                    inString = false
                    var next = i + 1
                    while next < bytes.count && [9, 10, 13, 32].contains(bytes[next]) { next += 1 }
                    if rejectDuplicateKeys, next < bytes.count && bytes[next] == 58 {
                        guard !keys.isEmpty, keys[keys.count - 1] != nil else { throw V2Error.invalid }
                        let key =
                            try (escaped ? nil : plainKey(bytes[(start + 1)..<i]))
                            ?? keyDecoder.decode(String.self, from: Data(bytes[start...i]))
                        guard keys[keys.count - 1]!.insert(key).inserted else { throw V2Error.invalid }
                    }
                }
            } else if b == 34 {
                inString = true
                escaped = false
                start = i
            } else if b == 123 || b == 91 {
                keys.append(b == 123 ? Set<String>() : nil)
                guard keys.count <= 32 else { throw V2Error.invalid }
            } else if b == 125 || b == 93 {
                guard !keys.isEmpty else { throw V2Error.invalid }
                keys.removeLast()
            }
            i += 1
        }
    }

    private static func plainKey(_ bytes: ArraySlice<UInt8>) -> String? {
        bytes.contains(where: { $0 < 32 }) ? nil : String(bytes: bytes, encoding: .utf8)
    }
}

public enum V2Bytes {
    private static let digits = Array("0123456789abcdef".utf8)
    public static func hex(_ bytes: Data) -> String {
        var encoded = [UInt8]()
        encoded.reserveCapacity(bytes.count * 2)
        for byte in bytes {
            encoded.append(digits[Int(byte >> 4)])
            encoded.append(digits[Int(byte & 15)])
        }
        return String(decoding: encoded, as: UTF8.self)
    }
    public static func unhex(_ value: String) throws -> Data {
        guard value.utf8.count % 2 == 0, value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { throw V2Error.invalid }
        let bytes = Array(value.utf8)
        return Data(
            stride(from: 0, to: bytes.count, by: 2).map { index in
                func digit(_ b: UInt8) -> UInt8 { b <= 57 ? b - 48 : b - 87 }
                return digit(bytes[index]) * 16 + digit(bytes[index + 1])
            })
    }
    static func be(_ value: UInt64, count: Int) -> Data {
        Data(stride(from: (count - 1) * 8, through: 0, by: -8).map { UInt8(truncatingIfNeeded: value >> $0) })
    }
    static func uint(_ bytes: [UInt8], _ offset: Int, _ count: Int) -> UInt64 {
        bytes[offset..<(offset + count)].reduce(0) { ($0 << 8) | UInt64($1) }
    }
    static func uuid(_ string: String) throws -> Data {
        guard string.count == 36, UUID(uuidString: string) != nil else { throw V2Error.invalid }
        return try unhex(string.replacingOccurrences(of: "-", with: ""))
    }
}

public enum V2MonotonicClock {
    private static let origin = ContinuousClock.now
    public static func now() -> TimeInterval {
        let c = origin.duration(to: .now).components
        return Double(c.seconds) + Double(c.attoseconds) / 1e18
    }
}
