import Foundation

public struct GatewayControlFrames: Sendable {
    private var buffer = Data()
    public init() {}
    public mutating func append(_ bytes: Data) throws -> [Data] {
        guard bytes.count <= 2048, buffer.count + bytes.count <= ProtocolLimits.maxClipboardBytes + 2048 else {
            throw V2Error.size
        }
        buffer.append(bytes)
        var frames: [Data] = []
        while let first = buffer.first {
            func length(_ offset: Int, _ count: Int, _ base: Int, maximum: Int = 2048) throws -> Int? {
                guard buffer.count >= offset + count else { return nil }
                let n = buffer.dropFirst(offset).prefix(count).reduce(0) { ($0 << 8) | Int($1) }
                guard n <= maximum - base else { throw V2Error.size }
                return base + n
            }
            let size: Int?
            switch first {
            case 0: size = 14
            case 1: size = try length(1, 4, 5)
            case 126: size = 41
            case 125: size = 2
            case 2: size = 32
            case 3: size = 21
            case 4, 8, 10: size = 2
            case 5, 6, 7, 11, 15, 17: size = 1
            case 9: size = try length(10, 4, 14, maximum: ProtocolLimits.maxClipboardBytes)
            case 12:
                if buffer.count < 8 {
                    size = nil
                } else {
                    size = try length(8 + Int(buffer[7]), 2, 10 + Int(buffer[7]))
                }
            case 13: size = try length(3, 2, 5)
            case 14: size = 3
            case 16: size = try length(1, 1, 2)
            default: throw GatewayError.unsupportedProfile
            }
            guard let size, buffer.count >= size else { break }
            frames.append(Data(buffer.prefix(size)))
            buffer.removeFirst(size)
            buffer = Data(buffer)
        }
        return frames
    }
    public mutating func finish() throws { guard buffer.isEmpty else { throw V2Error.invalid } }
}
