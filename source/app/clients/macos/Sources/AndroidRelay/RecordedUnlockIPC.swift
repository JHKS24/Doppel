import Darwin
import Foundation

enum RecordedUnlockMemory {
    static func disableCoreDumps() -> Bool {
        var limit = rlimit(rlim_cur: 0, rlim_max: 0)
        return setrlimit(RLIMIT_CORE, &limit) == 0
    }
}

struct RecordedUnlockPacket: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    enum Op: UInt8, Sendable {
        case probe = 1, record, stopRecord, replay, step, end, status
        case ready = 101, recording, event, recorded, replaying, sent, ended, recordRequested
    }
    enum Action: UInt8, Sendable { case down, up, move, cancel, keyDown, keyUp, text, key }
    enum Reason: UInt8, Sendable { case ok, timeout, unsupported, geometry, cancelled, limit, user, io, invalid }
    var op: Op
    var reason: Reason = .ok
    var action: UInt8 = 0
    var token: UInt64
    var sequence: UInt32 = 0
    var width: UInt16 = 0
    var height: UInt16 = 0
    var x: UInt32 = 0
    var y: UInt32 = 0
    var elapsed: UInt32 = 0
    static let size = 36
    var description: String { "RecordedUnlockPacket(redacted)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:]) }

    func bytes() -> Data {
        var result = Data(repeating: 0, count: Self.size)
        result.replaceSubrange(0..<4, with: [82, 85, 48, 49])
        result[4] = op.rawValue
        result[5] = reason.rawValue
        result[6] = action
        func put(_ value: UInt64, _ at: Int, _ count: Int) {
            for i in 0..<count { result[at + i] = UInt8(truncatingIfNeeded: value >> (8 * (count - 1 - i))) }
        }
        put(token, 8, 8)
        put(UInt64(sequence), 16, 4)
        put(UInt64(width), 20, 2)
        put(UInt64(height), 22, 2)
        put(UInt64(x), 24, 4)
        put(UInt64(y), 28, 4)
        put(UInt64(elapsed), 32, 4)
        return result
    }
    func command() -> Data {
        var raw = bytes()
        defer { raw.resetBytes(in: 0..<raw.count) }
        let hex: [UInt8] = Array("0123456789abcdef".utf8)
        var result = Data("UNLOCK ".utf8)
        for byte in raw {
            result.append(hex[Int(byte >> 4)])
            result.append(hex[Int(byte & 15)])
        }
        result.append(10)
        return result
    }
    static func decode(_ data: Data) -> Self? {
        guard data.count == size else { return nil }
        let b = data.startIndex
        func get(_ at: Int, _ count: Int) -> UInt64 {
            data[(b + at)..<(b + at + count)].reduce(0) { ($0 << 8) | UInt64($1) }
        }
        guard get(0, 4) == 0x5255_3031, data[b + 7] == 0,
            let op = Op(rawValue: data[b + 4]), let reason = Reason(rawValue: data[b + 5]),
            get(8, 8) != 0, data[b + 6] <= Action.key.rawValue
        else { return nil }
        return .init(
            op: op, reason: reason, action: data[b + 6], token: get(8, 8), sequence: UInt32(get(16, 4)),
            width: UInt16(get(20, 2)), height: UInt16(get(22, 2)), x: UInt32(get(24, 4)), y: UInt32(get(28, 4)),
            elapsed: UInt32(get(32, 4)))
    }
    mutating func clear() {
        token = 0
        sequence = 0
        x = 0
        y = 0
        elapsed = 0
        width = 0
        height = 0
    }
}

final class RecordedUnlockPacketParser {
    private var pending = Data()
    private(set) var failed = false
    func consume(_ bytes: Data, receive: (RecordedUnlockPacket) -> Void) {
        guard !failed else { return }
        for byte in bytes {
            pending.append(byte)
            if pending.count == RecordedUnlockPacket.size {
                guard var packet = RecordedUnlockPacket.decode(pending), packet.op.rawValue >= 101 else {
                    clear()
                    failed = true
                    return
                }
                pending.resetBytes(in: 0..<pending.count)
                pending.removeAll(keepingCapacity: true)
                receive(packet)
                packet.clear()
            }
        }
    }
    func clear() {
        pending.resetBytes(in: 0..<pending.count)
        pending.removeAll(keepingCapacity: false)
    }
    deinit { clear() }
}
