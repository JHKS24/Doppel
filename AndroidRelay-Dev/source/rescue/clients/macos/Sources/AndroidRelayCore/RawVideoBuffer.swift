import Foundation

public struct RawVideoPacket: Sendable {
    public let bytes: Data
    public let isFrame: Bool
}
public struct RawVideoPressure: Sendable {
    public let droppedFrames: UInt64
    public let staleFrames: UInt64
    public let congestionEvents: UInt64
    public let queuedBytes: Int
    public let oldestMilliseconds: Int
    public let waitingForKeyFrame: Bool
    public let completeFrames: UInt64
    public let lastCompleteFrameSystemUptimeMilliseconds: Int64?
    public let receivedBytes: UInt64
    public let codecID: Int?
    public let width: Int?
    public let height: Int?
    public init(
        droppedFrames: UInt64, queuedBytes: Int, oldestMilliseconds: Int, waitingForKeyFrame: Bool,
        receivedBytes: UInt64 = 0, congestionEvents: UInt64 = 0, codecID: Int? = nil, width: Int? = nil,
        height: Int? = nil, completeFrames: UInt64 = 0, lastCompleteFrameSystemUptimeMilliseconds: Int64? = nil,
        staleFrames: UInt64 = 0
    ) {
        self.droppedFrames = droppedFrames
        self.congestionEvents = congestionEvents
        self.queuedBytes = queuedBytes
        self.staleFrames = staleFrames
        self.oldestMilliseconds = oldestMilliseconds
        self.waitingForKeyFrame = waitingForKeyFrame
        self.completeFrames = completeFrames
        self.lastCompleteFrameSystemUptimeMilliseconds = lastCompleteFrameSystemUptimeMilliseconds
        self.receivedBytes = receivedBytes
        self.codecID = codecID
        self.width = width
        self.height = height
    }
}

public final class RawVideoBuffer: @unchecked Sendable {
    private static let maximumAge: TimeInterval = 0.150
    public static let resumeCapability = "screenVideoResumeV1"
    public static let resumeFormat = "scrcpy-resume-v1"
    private(set) var resumable = false
    func enableResumption() { resumable = true }
    private var fragmentSequence: UInt64 = 0, fragmentOffset = 0, metadataSkip = 0
    private var resumeAtKey = true
    private struct Entry {
        let packet: RawVideoPacket
        let at: TimeInterval
        let key: Bool
    }
    private let lock = NSLock()
    private var budget: Int
    private let now: @Sendable () -> TimeInterval
    private var reset: @Sendable () -> Void
    private var recoveryEnabled = true
    private var initial = Data(), header = Data(), payload = Data()
    private var remaining = 0, packetLength = 0
    private var packetStarted: TimeInterval = 0
    private var checkpointBytes = 0
    private var completionBudget: TimeInterval {
        key ? 8 : min(8, max(1, Double(checkpointBytes + 12 + packetLength) / (128 * 1024)))
    }
    private var skip = false, config = false, key = false
    private var queue: [Entry] = []
    private var queuedBytes = 0, metadataBytes = 0
    private var waitingForKey = true
    private var drops: UInt64 = 0
    private var staleFrames: UInt64 = 0
    private var congestionEvents: UInt64 = 0
    private var needsRecovery = false
    private var receivedBytes: UInt64 = 0
    private var receivedFrames: UInt64 = 0
    private var lastCompleteFrameAt: Int64?
    private var codecID: Int?, width: Int?, height: Int?
    private var lastReset = -Double.infinity
    private var failure: Error?
    private var ended = false
    private var waiter: CheckedContinuation<RawVideoPacket, Error>?
    public init(
        budget: Int = 2 * 1024 * 1024,
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        requestReset: @escaping @Sendable () -> Void = {}
    ) {
        self.budget = max(1024, budget)
        self.now = now
        reset = requestReset
    }
    var frameBudget: Int { lock.withLock { budget } }
    static func quarantine(budget: Int) -> RawVideoBuffer {
        let raw = RawVideoBuffer(budget: min(2 * 1024 * 1024, budget))
        raw.recoveryEnabled = false
        return raw
    }
    func bindRecovery(from configured: RawVideoBuffer) {
        let (handler, targetBudget) = configured.lock.withLock { (configured.reset, configured.budget) }
        let ask = lock.withLock {
            budget = targetBudget
            reset = handler
            recoveryEnabled = true
            if !config, remaining > 0, packetLength + 12 > budget {
                skip = true
                payload.removeAll(keepingCapacity: false)
            }
            if queuedBytes - metadataBytes > budget { dropFrames(congestion: true) }
            return needsReset()
        }
        if ask { handler() }
    }
    public var receivedVideoFrames: UInt64 { lock.withLock { receivedFrames } }
    public var pressure: RawVideoPressure {
        lock.withLock {
            RawVideoPressure(
                droppedFrames: drops, queuedBytes: queuedBytes,
                oldestMilliseconds: Int(
                    max(0, now() - (queue.first(where: { $0.packet.isFrame })?.at ?? now())) * 1000),
                waitingForKeyFrame: waitingForKey, receivedBytes: receivedBytes, congestionEvents: congestionEvents,
                codecID: codecID, width: width, height: height, completeFrames: receivedFrames,
                lastCompleteFrameSystemUptimeMilliseconds: lastCompleteFrameAt, staleFrames: staleFrames)
        }
    }
    public func offer(_ bytes: Data, end: Bool, sequence: UInt64 = 0) {
        var bytes = Data(bytes)
        var recovery: (@Sendable () -> Void)?
        lock.withLock {
            guard failure == nil, !ended else { return }
            do {
                if resumable && !end {
                    guard bytes.count > 8 else { throw V2Error.invalid }
                    let offset = integer(bytes, 0)
                    let checkpoint = integer(bytes, 4) & 0x7fff_ffff
                    let changed = bytes[4] & 0x80 != 0
                    guard offset <= 26 * 1024 * 1024,
                        (checkpoint == 0 && !changed) || (81...262144).contains(checkpoint)
                    else { throw V2Error.size }
                    if sequence != fragmentSequence || (offset != 0 && offset != fragmentOffset) {
                        header.removeAll()
                        payload.removeAll()
                        remaining = 0
                        if initial.count < 69 { initial.removeAll() }
                        dropFrames(congestion: true)
                        resumeAtKey = true
                    }
                    fragmentSequence = sequence + 1
                    fragmentOffset = offset + bytes.count - 8
                    if offset == 0 {
                        checkpointBytes = checkpoint
                        metadataSkip =
                            checkpoint > 0 && (resumeAtKey || changed) ? (initial.count == 69 ? 69 : 0) : checkpoint
                        if checkpoint > 0 {
                            resumeAtKey = false
                            needsRecovery = false
                        }
                    }
                    bytes =
                        resumeAtKey
                        ? Data() : Data(bytes.dropFirst(8 + min(bytes.count - 8, max(0, metadataSkip - offset))))
                }
                receivedBytes &+= UInt64(bytes.count)
                if end {
                    if resumable {
                        if remaining > 0 || !header.isEmpty { drops &+= 1 }
                        header.removeAll()
                        payload.removeAll()
                        remaining = 0
                    } else {
                        guard remaining == 0, header.isEmpty, initial.count == 69 else { throw V2Error.invalid }
                    }
                    ended = true
                } else {
                    var offset = 0
                    if initial.count < 69 {
                        let count = min(bytes.count, 69 - initial.count)
                        initial.append(bytes.prefix(count))
                        offset += count
                        if initial.count == 69 {
                            let codec = integer(initial, 65)
                            guard codec == 0x6832_3634 || codec == 0x6832_3635 else { throw V2Error.invalid }
                            codecID = codec
                            try append(initial, frame: false)
                        }
                    }
                    while offset < bytes.count {
                        if remaining > 0 {
                            let count = min(remaining, bytes.count - offset)
                            if !skip { payload.append(bytes[offset..<(offset + count)]) }
                            remaining -= count
                            offset += count
                            if remaining == 0 {
                                if !config {
                                    receivedFrames &+= 1
                                    lastCompleteFrameAt = Int64(now() * 1000)
                                }
                                if resumable, !config, now() - packetStarted > completionBudget {
                                    let before = drops
                                    dropFrames(congestion: true)
                                    drops &+= 1
                                    staleFrames &+= drops - before
                                } else if skip {
                                    dropFrames(congestion: true)
                                    drops &+= 1
                                } else if config {
                                    try append(header + payload, frame: false)
                                } else {
                                    evictOldFrames()
                                    if key {
                                        waitingForKey = false
                                        needsRecovery = false
                                    }
                                    if waitingForKey {
                                        drops &+= 1
                                    } else if queuedBytes - metadataBytes + header.count + payload.count > budget
                                        || queue.filter({ $0.packet.isFrame }).count >= 120
                                    {
                                        dropFrames(congestion: true)
                                        if key {
                                            waitingForKey = false
                                            needsRecovery = false
                                            try append(header + payload, frame: true)
                                        } else {
                                            drops &+= 1
                                        }
                                    } else {
                                        try append(header + payload, frame: true)
                                    }
                                }
                                header.removeAll(keepingCapacity: true)
                                payload.removeAll(keepingCapacity: true)
                            }
                            continue
                        }
                        let count = min(12 - header.count, bytes.count - offset)
                        if header.isEmpty { packetStarted = now() }
                        header.append(bytes[offset..<(offset + count)])
                        offset += count
                        guard header.count == 12 else { continue }
                        if header[0] & 0x80 != 0 {
                            guard (1...16384).contains(integer(header, 4)), (1...16384).contains(integer(header, 8))
                            else { throw V2Error.invalid }
                            width = integer(header, 4)
                            height = integer(header, 8)
                            dropFrames()
                            try append(header, frame: false)
                            header.removeAll(keepingCapacity: true)
                        } else {
                            packetLength = integer(header, 8)
                            guard (1...(25 * 1024 * 1024)).contains(packetLength) else { throw V2Error.size }
                            config = header[0] & 0x40 != 0
                            key = header[0] & 0x20 != 0
                            if config, packetLength > 64 * 1024 { throw V2Error.size }
                            skip = !config && packetLength + 12 > budget
                            remaining = packetLength
                        }
                    }
                }
            } catch {
                failure = error
                queue.removeAll()
                queuedBytes = 0
                metadataBytes = 0
            }
            recovery = needsReset() ? reset : nil
            deliver()
        }
        recovery?()
    }
    public func close(_ error: Error = GatewayError.closed) {
        lock.withLock {
            failure = error
            queue.removeAll()
            queuedBytes = 0
            metadataBytes = 0
            deliver()
        }
    }
    public func next() async throws -> RawVideoPacket {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                var recovery: (@Sendable () -> Void)?
                lock.withLock {
                    if waiter != nil {
                        continuation.resume(throwing: V2Error.busy)
                        return
                    }
                    if resumable { evictOldFrames() }
                    recovery = needsReset() ? reset : nil
                    waiter = continuation
                    deliver()
                }
                recovery?()
                if Task.isCancelled { close(CancellationError()) }
            }
        } onCancel: {
            self.close(CancellationError())
        }
    }
    private func integer(_ bytes: Data, _ at: Int) -> Int { bytes[at..<(at + 4)].reduce(0) { ($0 << 8) | Int($1) } }
    private func append(_ bytes: Data, frame: Bool) throws {
        guard queue.count < 256, frame || metadataBytes + bytes.count <= 256 * 1024 else { throw V2Error.size }
        queue.append(Entry(packet: RawVideoPacket(bytes: bytes, isFrame: frame), at: now(), key: frame && key))
        queuedBytes += bytes.count
        if !frame { metadataBytes += bytes.count }
    }
    private func dropFrames(congestion: Bool = false) {
        if congestion {
            needsRecovery = true
            congestionEvents &+= 1
        }
        for entry in queue where entry.packet.isFrame {
            drops &+= 1
            queuedBytes -= entry.packet.bytes.count
        }
        queue.removeAll { $0.packet.isFrame }
        waitingForKey = true
    }
    private func evictOldFrames() {
        if let oldest = queue.first(where: { $0.packet.isFrame }), now() - oldest.at > Self.maximumAge {
            if resumable, let keep = queue.lastIndex(where: { $0.key }), now() - queue[keep].at <= Self.maximumAge {
                let removed = queue[..<keep].filter { $0.packet.isFrame }
                drops &+= UInt64(removed.count)
                staleFrames &+= UInt64(removed.count)
                queuedBytes -= removed.reduce(0) { $0 + $1.packet.bytes.count }
                queue = queue[..<keep].filter { !$0.packet.isFrame } + queue[keep...]
                return
            }
            let before = drops
            dropFrames(congestion: true)
            staleFrames &+= drops - before
        }
    }
    private func needsReset() -> Bool {
        guard recoveryEnabled, waitingForKey, needsRecovery, !ended, failure == nil, now() - lastReset >= 2 else {
            return false
        }
        lastReset = now()
        return true
    }
    private func deliver() {
        guard let waiter else { return }
        if let failure {
            self.waiter = nil
            waiter.resume(throwing: failure)
        } else if !queue.isEmpty {
            let next = queue.removeFirst()
            queuedBytes -= next.packet.bytes.count
            if !next.packet.isFrame { metadataBytes -= next.packet.bytes.count }
            self.waiter = nil
            waiter.resume(returning: next.packet)
        } else if ended {
            self.waiter = nil
            waiter.resume(throwing: GatewayError.closed)
        }
    }
}
