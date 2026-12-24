import AndroidRelayCore
import Foundation

final class GatewayControlIngress: @unchecked Sendable {
    enum Failure: Error, Equatable { case closed, overflow }
    private let lock = NSLock()
    private var frames: [Data] = []
    private var bytes = 0
    private var waiter: CheckedContinuation<Data, Error>?
    private var capacityWaiter: CheckedContinuation<Bool, Error>?
    private var failure: Failure?
    private var trackpadDown = false
    private let frameLimit: Int
    private let byteLimit: Int
    init(frameLimit: Int = 256, byteLimit: Int = ProtocolLimits.maxClipboardBytes) {
        self.frameLimit = frameLimit
        self.byteLimit = byteLimit
    }
    var queuedFrames: Int { lock.withLock { frames.count } }

    func offer(_ input: [Data]) throws {
        var delivery: (CheckedContinuation<Data, Error>, Data)?
        var rejected: CheckedContinuation<Data, Error>?
        var error: Failure?
        lock.lock()
        if let failure {
            lock.unlock()
            throw failure
        }
        for frame in input {
            guard !frame.isEmpty, frame.count <= (frame.first == 9 ? ProtocolLimits.maxClipboardBytes : 2048) else {
                error = .overflow
                break
            }
            if let tail = frames.last, let merged = Self.merge(tail, frame, trackpadDown: trackpadDown) {
                frames[frames.count - 1] = merged
            } else {
                guard frames.count < frameLimit, frame.count <= byteLimit - bytes else {
                    error = .overflow
                    break
                }
                frames.append(frame)
                bytes += frame.count
            }
            if frame.count == 32, frame.first == 2, frame.dropFirst(2).prefix(8) == Self.trackpadPointer {
                switch frame.dropFirst().first {
                case 0: trackpadDown = true
                case 1, 3: trackpadDown = false
                default: break
                }
            }
        }
        if let error {
            failure = error
            frames.removeAll()
            bytes = 0
            trackpadDown = false
            rejected = waiter
            waiter = nil
        } else if let waiter, !frames.isEmpty {
            self.waiter = nil
            let frame = frames.removeFirst()
            bytes -= frame.count
            delivery = (waiter, frame)
        }
        lock.unlock()
        if let error {
            rejected?.resume(throwing: error)
            throw error
        }
        if let delivery { delivery.0.resume(returning: delivery.1) }
    }

    func offerWhenReady(_ input: [Data]) async throws {
        for frame in input {
            guard !frame.isEmpty,
                frame.count <= min(frame.first == 9 ? ProtocolLimits.maxClipboardBytes : 2048, byteLimit)
            else { throw Failure.overflow }
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                while true {
                    let ready = try await withCheckedThrowingContinuation { (done: CheckedContinuation<Bool, Error>) in
                        lock.lock()
                        if let failure {
                            lock.unlock()
                            done.resume(throwing: failure)
                            return
                        }
                        if Task.isCancelled {
                            lock.unlock()
                            done.resume(throwing: CancellationError())
                            return
                        }
                        let merges = frames.last.flatMap { Self.merge($0, frame, trackpadDown: trackpadDown) } != nil
                        if merges || (frames.count < frameLimit && frame.count <= byteLimit - bytes) {
                            lock.unlock()
                            done.resume(returning: true)
                        } else {
                            capacityWaiter = done
                            lock.unlock()
                        }
                    }
                    if ready { break }
                }
                try offer([frame])
            } onCancel: {
                self.close()
            }
        }
    }

    func next() async throws -> Data {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if let failure {
                    lock.unlock()
                    continuation.resume(throwing: failure)
                } else if !frames.isEmpty {
                    let frame = frames.removeFirst()
                    bytes -= frame.count
                    let capacity = capacityWaiter
                    capacityWaiter = nil
                    lock.unlock()
                    capacity?.resume(returning: false)
                    continuation.resume(returning: frame)
                } else if waiter != nil {
                    lock.unlock()
                    continuation.resume(throwing: V2Error.busy)
                } else {
                    waiter = continuation
                    lock.unlock()
                }
            }
        } onCancel: {
            self.close()
        }
    }

    func wakeForRecovery() {
        lock.lock()
        guard failure == nil else {
            lock.unlock()
            return
        }
        let waiting = waiter
        waiter = nil
        if waiting == nil && frames.isEmpty { frames.append(Data()) }
        lock.unlock()
        waiting?.resume(returning: Data())
    }

    func close(_ reason: Failure = .closed) {
        lock.lock()
        if failure == nil { failure = reason }
        let waiting = waiter
        let capacity = capacityWaiter
        waiter = nil
        capacityWaiter = nil
        frames.removeAll()
        bytes = 0
        trackpadDown = false
        lock.unlock()
        capacity?.resume(throwing: reason)
        waiting?.resume(throwing: reason)
    }

    private static let trackpadPointer = Data([0, 0, 0x41, 0x52, 0x4c, 0x59, 0x54, 0x50])

    private static func merge(_ older: Data, _ newer: Data, trackpadDown: Bool) -> Data? {
        if older.count == 21, newer.count == 21, older.first == 3, newer.first == 3 {
            return mergeWheel(older, newer)
        }
        guard older.count == 32, newer.count == 32,
            Array(older.prefix(2)) == [2, 2] || Array(older.prefix(2)) == [2, 7],
            older.prefix(10) == newer.prefix(10),
            older.dropFirst(18) == newer.dropFirst(18)
        else { return nil }
        let pointer = older.dropFirst(2).prefix(8)
        let mouse = pointer.allSatisfy { $0 == 255 }
        let trackpad = trackpadDown && pointer == trackpadPointer && older.dropFirst().first == 2
        return mouse || trackpad ? newer : nil
    }

    private static func mergeWheel(_ older: Data, _ newer: Data) -> Data? {
        guard older.prefix(13) == newer.prefix(13), older.dropFirst(17) == newer.dropFirst(17) else { return nil }
        var result = Array(older)
        let input = Array(newer)
        guard (result[9] != 0 || result[10] != 0), (result[11] != 0 || result[12] != 0) else { return nil }
        for offset in [13, 15] {
            let a = Int32(Int16(bitPattern: UInt16(result[offset]) << 8 | UInt16(result[offset + 1])))
            let b = Int32(Int16(bitPattern: UInt16(input[offset]) << 8 | UInt16(input[offset + 1])))
            guard a == 0 || b == 0 || (a < 0) == (b < 0) else { return nil }
            let sum = a + b
            guard sum >= Int32(Int16.min), sum <= Int32(Int16.max) else { return nil }
            let bits = UInt16(bitPattern: Int16(sum))
            result[offset] = UInt8(bits >> 8)
            result[offset + 1] = UInt8(truncatingIfNeeded: bits)
        }
        return Data(result)
    }
}
