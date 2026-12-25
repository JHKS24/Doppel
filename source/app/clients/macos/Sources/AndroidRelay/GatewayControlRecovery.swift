import Foundation

struct GatewayControlRecovery {
    private var held: [Data: Data] = [:]
    private var keyboards = Set<Data>()
    private(set) var releases: [Data] = []

    mutating func sent(_ frame: Data) {
        recordDevice(frame)
        guard let (key, release, ending) = contact(frame) else { return }
        if ending { held.removeValue(forKey: key) } else { held[key] = release }
    }
    mutating func uncertain(_ frame: Data) {
        recordDevice(frame)
        if let (key, release, _) = contact(frame) { held[key] = release }
        for release in held.values where !releases.contains(release) { releases.append(release) }
        held.removeAll()
    }
    mutating func rejected(_ frame: Data) {
        if let (key, _, ending) = contact(frame), ending, held[key] != nil { return }
        uncertain(frame)
    }
    mutating func released(_ frame: Data) { releases.removeAll { $0 == frame } }

    private mutating func recordDevice(_ frame: Data) {
        guard frame.count >= 3, frame.first == 12 || frame.first == 14 else { return }
        let key = Data([13]) + frame.dropFirst().prefix(2)
        keyboards.remove(key)
        held.removeValue(forKey: key)
        releases.removeAll { $0.prefix(3) == key }
        guard frame.first == 12, frame.count >= 10 else { return }
        let descriptorOffset = 10 + Int(frame[7])
        guard frame.count >= descriptorOffset else { return }
        let size = Int(frame[descriptorOffset - 2]) << 8 | Int(frame[descriptorOffset - 1])
        guard frame.count == descriptorOffset + size,
            frame.dropFirst(descriptorOffset) == Self.keyboardDescriptor
        else { return }
        keyboards.insert(key)
    }

    private func contact(_ frame: Data) -> (Data, Data, Bool)? {
        var release = frame
        if frame.count == 13, frame.first == 13, frame[3] == 0, frame[4] == 8,
            keyboards.contains(Data(frame.prefix(3)))
        {
            release.replaceSubrange(5..<13, with: repeatElement(UInt8(0), count: 8))
            return (Data(frame.prefix(3)), release, frame.dropFirst(5).allSatisfy { $0 == 0 })
        }
        if frame.count == 2, frame.first == 4 { return (Data([4]), Data([4, 1]), frame.last == 1) }
        if frame.count == 14, frame.first == 0 {
            release[1] = 1
            return (Data(frame.prefix(1) + frame.dropFirst(2).prefix(4)), release, frame[1] == 1)
        }
        if frame.count == 32, frame.first == 2, [0, 1, 2, 3].contains(frame[1]) {
            release[1] = 3
            release.replaceSubrange(22..<32, with: repeatElement(UInt8(0), count: 10))
            return (Data(frame.prefix(1) + frame.dropFirst(2).prefix(8)), release, frame[1] == 1 || frame[1] == 3)
        }
        return nil
    }

    private static let keyboardDescriptor = Data([
        0x05, 0x01, 0x09, 0x06, 0xa1, 0x01, 0x05, 0x07, 0x19, 0xe0, 0x29, 0xe7,
        0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x08, 0x81, 0x02, 0x75, 0x08,
        0x95, 0x01, 0x81, 0x01, 0x05, 0x08, 0x19, 0x01, 0x29, 0x05, 0x75, 0x01,
        0x95, 0x05, 0x91, 0x02, 0x75, 0x03, 0x95, 0x01, 0x91, 0x01, 0x05, 0x07,
        0x19, 0x00, 0x29, 0x65, 0x15, 0x00, 0x25, 0x65, 0x75, 0x08, 0x95, 0x06,
        0x81, 0x00, 0xc0,
    ])
}
