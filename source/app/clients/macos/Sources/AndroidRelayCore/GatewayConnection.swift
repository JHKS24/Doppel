import Foundation

public enum GatewayError: Error, Equatable, Sendable, Codable {
    case rejected(V2ErrorCode), timedOut, closed, directUnavailable, wrongRoute, sequence, unsupportedProfile
}

public final class GatewayResponseTiming: @unchecked Sendable {
    private let lock = NSLock()
    private var completedAt: TimeInterval?
    public init() {}
    public var completionMonotonicTime: TimeInterval? { lock.withLock { completedAt } }
    fileprivate func finish() {
        lock.withLock {
            if completedAt == nil { completedAt = ProcessInfo.processInfo.systemUptime }
        }
    }
}

public final class GatewayControlAcknowledgement: @unchecked Sendable {
    private let lock = NSLock()
    private let cancelRequest: @Sendable () -> Void
    public let timing = GatewayResponseTiming()
    private var result: Result<V2GatewayResult, Error>?
    private var waiters: [CheckedContinuation<V2GatewayResult, Error>] = []
    private var timer: Task<Void, Never>?
    fileprivate init(cancel: @escaping @Sendable () -> Void) { cancelRequest = cancel }
    fileprivate func install(_ timer: Task<Void, Never>) {
        let finished = lock.withLock {
            if result != nil { return true }
            self.timer = timer
            return false
        }
        if finished { timer.cancel() }
    }
    fileprivate func finish(_ result: Result<V2GatewayResult, Error>) {
        let (waiting, timer) = lock.withLock {
            guard self.result == nil else {
                return ([] as [CheckedContinuation<V2GatewayResult, Error>], nil as Task<Void, Never>?)
            }
            self.result = result
            timing.finish()
            let waiting = waiters
            let timer = self.timer
            waiters.removeAll()
            self.timer = nil
            return (waiting, timer)
        }
        timer?.cancel()
        waiting.forEach { $0.resume(with: result) }
    }
    fileprivate func checkFailure() throws {
        try lock.withLock { if case .failure(let error) = result { throw error } }
    }
    public func acknowledged() async throws -> V2GatewayResult {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    if let result { continuation.resume(with: result) } else { waiters.append(continuation) }
                }
                if Task.isCancelled { cancelRequest() }
            }
        } onCancel: {
            self.cancelRequest()
        }
    }
}

public struct GatewayMedia: Sendable, Equatable {
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.resourceID == rhs.resourceID && lhs.lane == rhs.lane && lhs.sequence == rhs.sequence && lhs.end == rhs.end
            && lhs.bytes == rhs.bytes
    }
    private(set) var validated = false
    public let resourceID: String
    public let lane: Int
    public let sequence: UInt64
    public let end: Bool
    public let bytes: Data
    public var receivedAt: Double?
    public init(resourceID: String, lane: Int, sequence: UInt64, end: Bool, bytes: Data) {
        self.resourceID = resourceID
        self.lane = lane
        self.sequence = sequence
        self.end = end
        self.bytes = bytes
    }
    func validate() throws {
        if validated { return }
        guard resourceID.utf8.count == 32,
            resourceID.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
            (0...2).contains(lane), sequence <= Int64.max, bytes.count <= 32768,
            end ? bytes.isEmpty : !bytes.isEmpty
        else { throw V2Error.invalid }
    }
    public func encoded() throws -> Data {
        try validate()
        var id = Data()
        var index = resourceID.startIndex
        for _ in 0..<16 {
            let next = resourceID.index(index, offsetBy: 2)
            guard let value = UInt8(resourceID[index..<next], radix: 16) else { throw V2Error.invalid }
            id.append(value)
            index = next
        }
        return id + Data([UInt8(lane), end ? 1 : 0]) + V2Bytes.be(sequence, count: 8) + bytes
    }
    public static func decode(_ data: Data) throws -> Self {
        let data = Data(data)
        guard (26...32794).contains(data.count), data[16] <= 2, data[17] <= 1 else { throw V2Error.size }
        let sequence = data[18..<26].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        var value = Self(
            resourceID: V2Bytes.hex(data.prefix(16)), lane: Int(data[16]), sequence: sequence,
            end: data[17] == 1, bytes: Data(data.dropFirst(26)))
        try value.validate()
        value.validated = true
        return value
    }
}

public struct GatewaySequenceRejection: Codable, Equatable, Sendable {
    public let expected: UInt64
    public let received: UInt64
    public let lane: Int
    public let end: Bool
    public let alreadyEnded: Bool
}

private final class GatewayOpaqueBudget: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = 0
    private let limit = 16 * 1024 * 1024
    func reserve(_ count: Int) -> Bool {
        lock.withLock {
            guard count >= 0, bytes + count <= limit else { return false }
            bytes += count
            return true
        }
    }
    func release(_ count: Int) {
        lock.withLock {
            bytes -= count
            assert(bytes >= 0)
        }
    }
}

public final class GatewayInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var queued: [GatewayMedia] = []
    private var size = 0
    private var sequences = [UInt64](repeating: 0, count: 3)
    private var ended = Set<Int>()
    private var sequenceRejection: GatewaySequenceRejection?
    private var sequenceReported = false
    fileprivate func takeSequenceRejection() -> GatewaySequenceRejection? {
        lock.withLock {
            guard !sequenceReported, let sequenceRejection else { return nil }
            sequenceReported = true
            return sequenceRejection
        }
    }
    public var firstSequenceRejection: GatewaySequenceRejection? { lock.withLock { sequenceRejection } }
    private var failure: Error?
    private var mediaPolicyBound = true
    private var resumeVideo = false
    private var consumerRetired = false
    private var waiters: [(UUID, CheckedContinuation<GatewayMedia, Error>)] = []
    private var video: RawVideoBuffer?
    private let quarantineBudget: Int?
    private let opaqueBudget: GatewayOpaqueBudget?
    public func hasEnded(_ lane: Int) -> Bool { lock.withLock { ended.contains(lane) } }
    fileprivate func isLive(terminalLane: Int) -> Bool {
        lock.withLock { failure == nil && !consumerRetired && !ended.contains(terminalLane) }
    }
    fileprivate var isConsumerRetired: Bool { lock.withLock { consumerRetired } }
    public var receivedVideoFrames: UInt64 { lock.withLock { video?.receivedVideoFrames ?? 0 } }
    public var rawVideo: RawVideoBuffer? { lock.withLock { video } }
    public init(rawVideo: RawVideoBuffer? = nil) {
        video = rawVideo
        resumeVideo = rawVideo?.resumable == true
        quarantineBudget = nil
        opaqueBudget = nil
    }
    fileprivate init(quarantineBudget: Int, opaqueBudget: GatewayOpaqueBudget) {
        video = nil
        self.quarantineBudget = quarantineBudget
        self.opaqueBudget = opaqueBudget
        mediaPolicyBound = false
    }
    deinit { opaqueBudget?.release(size) }
    fileprivate func bindRawVideo(_ raw: RawVideoBuffer?) {
        lock.withLock {
            guard let raw, !consumerRetired else { return }
            if let video {
                if video !== raw { video.bindRecovery(from: raw) }
                return
            }
            video = raw
            for value in queued where value.lane == 0 {
                raw.offer(value.bytes, end: value.end, sequence: value.sequence)
                if !value.end {
                    size -= value.bytes.count
                    opaqueBudget?.release(value.bytes.count)
                }
            }
            queued.removeAll { $0.lane == 0 && !$0.end }
        }
    }
    public func offer(_ value: GatewayMedia) throws {
        var value = value
        if value.receivedAt == nil { value.receivedAt = ProcessInfo.processInfo.systemUptime }
        try value.validate()
        try lock.withLock {
            if let failure { throw failure }
            if mediaPolicyBound {
                if try !validateSequence(value) { return }
            }
            if consumerRetired { return }
            if value.lane == 0, let video {
                video.offer(value.bytes, end: value.end, sequence: value.sequence)
                if !value.end { return }
            }
            if !waiters.isEmpty {
                waiters.removeFirst().1.resume(returning: value)
                return
            }
            let recordLimit = quarantineBudget == nil ? 256 : 512
            let byteLimit = quarantineBudget ?? 2 * 1024 * 1024
            guard queued.count < recordLimit, size + value.bytes.count <= byteLimit,
                opaqueBudget?.reserve(value.bytes.count) != false
            else { throw V2Error.size }
            queued.append(value)
            size += value.bytes.count
        }
    }
    fileprivate func bindMediaPolicy(resume: Bool) throws {
        try lock.withLock {
            guard !mediaPolicyBound else { return }
            resumeVideo = resume
            var admitted: [GatewayMedia] = []
            for value in queued {
                if try validateSequence(value) {
                    admitted.append(value)
                } else {
                    size -= value.bytes.count
                    opaqueBudget?.release(value.bytes.count)
                }
            }
            queued = admitted
            mediaPolicyBound = true
        }
    }
    private func validateSequence(_ value: GatewayMedia) throws -> Bool {
        if resumeVideo && value.lane == 0 {
            if ended.contains(0) { return false }
            if value.sequence < sequences[0] { return false }
            sequences[0] = value.sequence + 1
            if value.end { ended.insert(0) }
            return true
        }
        guard value.sequence == sequences[value.lane], !ended.contains(value.lane) else {
            if sequenceRejection == nil {
                sequenceRejection = GatewaySequenceRejection(
                    expected: sequences[value.lane], received: value.sequence, lane: value.lane, end: value.end,
                    alreadyEnded: ended.contains(value.lane))
            }
            throw GatewayError.sequence
        }
        sequences[value.lane] += 1
        if value.end { ended.insert(value.lane) }
        return true
    }
    fileprivate func retireConsumer() {
        let (old, raw) = lock.withLock {
            consumerRetired = true
            queued.removeAll()
            opaqueBudget?.release(size)
            size = 0
            let old = waiters
            let raw = video
            waiters.removeAll()
            video = nil
            return (old, raw)
        }
        raw?.close(CancellationError())
        old.forEach { $0.1.resume(throwing: CancellationError()) }
    }
    public func close(_ error: Error = GatewayError.closed) {
        let (old, raw) = lock.withLock {
            if consumerRetired, error is CancellationError {
                return ([] as [(UUID, CheckedContinuation<GatewayMedia, Error>)], nil as RawVideoBuffer?)
            }
            failure = error
            queued.removeAll()
            opaqueBudget?.release(size)
            size = 0
            let old = waiters
            waiters.removeAll()
            return (old, video)
        }
        raw?.close(error)
        old.forEach { $0.1.resume(throwing: error) }
    }
    private func cancelWaiter(_ id: UUID) {
        let old = lock.withLock { () -> CheckedContinuation<GatewayMedia, Error>? in
            guard let index = waiters.firstIndex(where: { $0.0 == id }) else { return nil }
            return waiters.remove(at: index).1
        }
        old?.resume(throwing: CancellationError())
    }
    public func next() async throws -> GatewayMedia {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else if let failure {
                        continuation.resume(throwing: failure)
                    } else if consumerRetired {
                        continuation.resume(throwing: CancellationError())
                    } else if !queued.isEmpty {
                        let value = queued.removeFirst()
                        size -= value.bytes.count
                        opaqueBudget?.release(value.bytes.count)
                        continuation.resume(returning: value)
                    } else {
                        waiters.append((id, continuation))
                    }
                }
            }
        } onCancel: {
            self.cancelWaiter(id)
        }
    }
}

public final class GatewayRouter: @unchecked Sendable {
    @MainActor public var guardReleaseReason: ScreenGuardReleaseReason? {
        didSet { guardReleaseReasonAt = ProcessInfo.processInfo.systemUptime }
    }
    @MainActor public private(set) var guardReleaseReasonAt: TimeInterval = 0
    private enum RequestKind: String {
        case screenStart, screenStop, screenControl, audioStart, audioStop, companionUpdate, provision
        case guardAcquire, guardRenew, guardRelease, screenQuality, updateCleanup
    }
    private struct Pending {
        let route: String
        let operation: RequestKind
        let resourceID: String?
        let rawVideo: RawVideoBuffer?
        let terminalLane: Int
        let send: @Sendable (Data) async throws -> Void
        let complete: @Sendable (Result<V2GatewayResult, Error>) -> Void
        var didFinish: (@Sendable () -> Void)?
        var sendTask: Task<Void, Never>?
        var sent: CheckedContinuation<Void, Error>?
        func finish(_ result: Result<V2GatewayResult, Error>) {
            sendTask?.cancel()
            didFinish?()
            complete(result)
            sent?.resume(with: result.map { _ in () })
        }
    }
    private struct AbandonedStart {
        let operation: RequestKind
        let send: @Sendable (Data) async throws -> Void
    }
    private let lock = NSLock()
    private var pending: [String: Pending] = [:]
    private var abandonedStarts: [String: AbandonedStart] = [:]
    private var resources: [String: (route: String, inbox: GatewayInbox, terminalLane: Int)] = [:]
    private var provisional: [String: (route: String, inbox: GatewayInbox)] = [:]
    private var retired: [String: String] = [:]
    private var closed = false
    private var sequenceObserver: (@Sendable (GatewaySequenceRejection) -> Void)?
    public var isClosed: Bool { lock.withLock { closed } }
    public func observeSequenceRejections(_ observer: @escaping @Sendable (GatewaySequenceRejection) -> Void) {
        lock.withLock { sequenceObserver = observer }
    }
    private let opaqueBudget = GatewayOpaqueBudget()
    public init() {}
    public func request(
        _ operation: V2GatewayOperation, route: String, timeout: Duration = .seconds(10),
        rawVideo: RawVideoBuffer? = nil, timing: GatewayResponseTiming? = nil,
        send: @escaping @Sendable (Data) async throws -> Void
    ) async throws -> V2GatewayResult {
        let bytes = try V2JSON.encode(operation)
        return try await request(
            id: operation.requestID, kind: RequestKind(rawValue: operation.operation.rawValue)!,
            resource: operation.resourceID, parameters: operation.parameters, bytes: bytes, route: route,
            timeout: timeout, rawVideo: rawVideo, timing: timing, send: send)
    }
    private func request(
        id: String, kind: RequestKind, resource: String?, parameters: [String: V2JSONValue],
        bytes: Data, route: String, timeout: Duration, rawVideo: RawVideoBuffer?,
        timing: GatewayResponseTiming? = nil, send: @escaping @Sendable (Data) async throws -> Void
    ) async throws -> V2GatewayResult {
        guard bytes.count <= 4096 else { throw V2Error.size }
        let timer = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            self?.fail(id, GatewayError.timedOut)
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let admitted = lock.withLock {
                    guard !closed, pending[id] == nil else { return false }
                    pending[id] = Pending(
                        route: route, operation: kind, resourceID: resource, rawVideo: rawVideo,
                        terminalLane: kind == .audioStart
                            ? 1 : (parameters["media"] == .string("google-video-v1") ? 2 : 0), send: send,
                        complete: {
                            timing?.finish()
                            continuation.resume(with: $0)
                        })
                    return true
                }
                guard admitted else {
                    timing?.finish()
                    continuation.resume(throwing: GatewayError.closed)
                    return
                }
                startSending(id, bytes: bytes, send: send)
            }
        } onCancel: {
            self.fail(id, CancellationError())
        }
    }
    private func startSending(_ id: String, bytes: Data, send: @escaping @Sendable (Data) async throws -> Void) {
        if Task.isCancelled {
            fail(id, CancellationError())
            return
        }
        lock.withLock {
            pending[id]?.sendTask = Task {
                do {
                    try Task.checkCancellation()
                    try await send(bytes)
                } catch is RelayControlSocketWriteError {
                    self.fail(id, ProductError.notConnected)
                    return
                } catch {
                    self.fail(id, error, sendFailed: true)
                    return
                }
                let sent = self.lock.withLock {
                    let sent = self.pending[id]?.sent
                    self.pending[id]?.sent = nil
                    return sent
                }
                sent?.resume()
            }
        }
    }
    fileprivate func sendControl(
        _ operation: V2GatewayOperation, route: String, timeout: Duration,
        send: @escaping @Sendable (Data) async throws -> Void
    ) async throws -> GatewayControlAcknowledgement {
        guard operation.operation == .screenControl, operation.resourceID != nil else { throw V2Error.invalid }
        let bytes = try V2JSON.encode(operation)
        let id = operation.requestID
        let acknowledgement = GatewayControlAcknowledgement { [weak self] in self?.fail(id, CancellationError()) }
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (sent: CheckedContinuation<Void, Error>) in
                let admitted = lock.withLock {
                    guard !closed, pending[id] == nil else { return false }
                    pending[id] = Pending(
                        route: route, operation: .screenControl, resourceID: operation.resourceID, rawVideo: nil,
                        terminalLane: 0, send: send, complete: { acknowledgement.finish($0) }, sent: sent)
                    return true
                }
                guard admitted else {
                    sent.resume(throwing: GatewayError.closed)
                    return
                }
                acknowledgement.install(
                    Task { [weak self] in
                        do { try await Task.sleep(for: timeout) } catch { return }
                        self?.fail(id, GatewayError.timedOut)
                    })
                startSending(id, bytes: bytes, send: send)
            }
            try Task.checkCancellation()
            try acknowledgement.checkFailure()
            return acknowledgement
        } onCancel: {
            self.fail(id, CancellationError())
        }
    }
    func cancelControl(_ id: String) {
        guard lock.withLock({ pending[id]?.operation == .screenControl }) else { return }
        fail(id, GatewayError.closed)
    }
    func onControlCompletion(_ id: String, perform: @escaping @Sendable () -> Void) -> Bool {
        lock.withLock {
            guard pending[id]?.operation == .screenControl else { return false }
            pending[id]?.didFinish = perform
            return true
        }
    }
    private func fail(_ id: String, _ error: Error, sendFailed: Bool = false) {
        let old = lock.withLock {
            let old = pending.removeValue(forKey: id)
            if !sendFailed, let old, old.resourceID == nil,
                [.screenStart, .audioStart, .guardAcquire].contains(old.operation)
            {
                abandonedStarts[id] = AbandonedStart(operation: old.operation, send: old.send)
            }
            if let old { discardUnclaimedMedia(route: old.route) }
            return old
        }
        old?.finish(.failure(error))
    }
    public func inbox(_ resourceID: String, route: String) throws -> GatewayInbox {
        try lock.withLock {
            guard let value = resources[resourceID] else { throw GatewayError.wrongRoute }
            return value.inbox
        }
    }
    public func ownsLiveResource(_ resourceID: String, route: String) -> Bool {
        lock.withLock {
            guard !closed, let value = resources[resourceID] else { return false }
            return value.inbox.isLive(terminalLane: value.terminalLane)
        }
    }
    public func retireConsumer(_ resourceID: String, route: String) throws {
        try lock.withLock {
            guard !closed else { throw GatewayError.closed }
            guard let value = resources[resourceID] else { throw GatewayError.wrongRoute }
            value.inbox.retireConsumer()
        }
    }
    public func acceptsRealtimeSignal(resourceID: String, route: String) throws -> Bool {
        try lock.withLock {
            guard !closed else { throw GatewayError.closed }
            if retired[resourceID] != nil { return false }
            guard let value = resources[resourceID] else { throw GatewayError.wrongRoute }
            return !value.inbox.isConsumerRetired && !value.inbox.hasEnded(value.terminalLane)
        }
    }
    @discardableResult public func receive(_ record: V2OpenedRecord, route: String, receivedAt: Double? = nil) throws
        -> Bool
    {
        if let failure = record.message as? V2Failure, let id = failure.requestID {
            let (request, abandoned) = lock.withLock {
                let request = pending.removeValue(forKey: id)
                let abandoned = abandonedStarts.removeValue(forKey: id) != nil
                if request != nil || abandoned { discardUnclaimedMedia(route: route) }
                return (request, abandoned)
            }
            guard let request else { return abandoned }
            request.finish(.failure(GatewayError.rejected(failure.code)))
            return true
        }
        if record.kind == .screenControl {
            let result: V2GatewayResult
            do {
                result =
                    try (record.message as? V2GatewayResult)
                    ?? V2JSON.decode(V2GatewayResult.self, from: record.plaintext)
            } catch {
                guard let fields = try? JSONDecoder().decode([String: V2JSONValue].self, from: record.plaintext),
                    fields["type"] == .string("gatewayResult"), case .string(let id) = fields["requestID"]
                else { throw error }
                fail(id, V2Error.invalid)
                return true
            }
            let abandoned: AbandonedStart? = try lock.withLock {
                guard let old = abandonedStarts[result.requestID] else { return nil }
                abandonedStarts[result.requestID] = nil
                if result.ok, let id = result.resourceID, [.screenStart, .audioStart].contains(old.operation) {
                    guard retired.count < 65536 else { throw V2Error.rekeyRequired }
                    retired[id] = route
                    provisional.removeValue(forKey: id)?.inbox.close()
                }
                discardUnclaimedMedia(route: route)
                return old
            }
            if let abandoned {
                if result.ok, result.guardPhase != .released, let id = result.resourceID {
                    let connection = GatewayConnection(
                        route: route, router: self, capabilities: ["remoteGuardV1"], send: abandoned.send)
                    Task {
                        let operation: V2HelperOperation =
                            abandoned.operation == .guardAcquire
                            ? .guardRelease : (abandoned.operation == .audioStart ? .audioStop : .screenStop)
                        _ = try? await connection.request(
                            operation, resourceID: id,
                            parameters: operation == .guardRelease ? ["action": .string("show")] : [:])
                    }
                }
                return true
            }
            let (request, bindingError, cleanup) = lock.withLock { () -> (Pending?, Error?, String?) in
                guard let current = pending[result.requestID] else { return (nil, nil, nil) }
                do {
                    if result.ok {
                        guard let id = result.resourceID else { throw V2Error.invalid }
                        if ![.screenStart, .audioStart].contains(current.operation),
                            !(current.operation == .guardAcquire && current.resourceID == nil), current.resourceID != id
                        {
                            throw GatewayError.wrongRoute
                        }
                    }
                    if result.ok, let id = result.resourceID, [.screenStart, .audioStart].contains(current.operation) {
                        guard resources[id] == nil, retired[id] == nil else { throw V2Error.busy }
                        if let early = provisional[id] {
                            try early.inbox.bindMediaPolicy(resume: current.rawVideo?.resumable == true)
                            early.inbox.bindRawVideo(current.rawVideo)
                            provisional.removeValue(forKey: id)
                            resources[id] = (early.route, early.inbox, current.terminalLane)
                        } else {
                            resources[id] = (route, GatewayInbox(rawVideo: current.rawVideo), current.terminalLane)
                        }
                    } else if result.ok, let id = result.resourceID,
                        [.screenStop, .audioStop].contains(current.operation)
                    {
                        guard retired.count < 65536 else { throw V2Error.rekeyRequired }
                        retired[id] = route
                        resources.removeValue(forKey: id)?.inbox.close()
                    }
                    let done = pending.removeValue(forKey: result.requestID)
                    discardUnclaimedMedia(route: route)
                    return (done, nil, nil)
                } catch {
                    let failed = pending.removeValue(forKey: result.requestID)
                    var cleanup: String?
                    if let failed, result.ok, [.screenStart, .audioStart].contains(failed.operation),
                        let id = result.resourceID, resources[id] == nil, retired[id] == nil
                    {
                        retired[id] = route
                        provisional.removeValue(forKey: id)?.inbox.close(error)
                        cleanup = id
                    }
                    discardUnclaimedMedia(route: route)
                    return (failed, error, cleanup)
                }
            }
            if let bindingError {
                request?.finish(.failure(bindingError))
                if let request, let cleanup {
                    let connection = GatewayConnection(route: route, router: self, send: request.send)
                    Task {
                        _ = try? await connection.request(
                            request.operation == .audioStart ? .audioStop : .screenStop, resourceID: cleanup)
                    }
                }
                return true
            }
            if let request {
                if result.ok {
                    request.finish(.success(result))
                } else if [.guardAcquire, .guardRenew, .guardRelease].contains(request.operation),
                    let reason = result.guardReason
                {
                    request.finish(.failure(ScreenGuardError.rejected(reason)))
                } else {
                    request.finish(.failure(GatewayError.rejected(result.code ?? .invalid)))
                }
            }
            return true
        }
        guard record.kind == .screenData else { return false }
        var value: GatewayMedia
        do { value = try GatewayMedia.decode(record.plaintext) } catch {
            if record.plaintext.count >= 16 {
                let id = V2Bytes.hex(record.plaintext.prefix(16))
                let inbox = lock.withLock { resources[id]?.inbox ?? provisional[id]?.inbox }
                inbox?.close(error)
            }
            throw error
        }
        value.receivedAt = receivedAt ?? ProcessInfo.processInfo.systemUptime
        if lock.withLock({ retired[value.resourceID] != nil }) { return true }
        let inbox = try lock.withLock {
            if let known = resources[value.resourceID].map({ (route: $0.route, inbox: $0.inbox) })
                ?? provisional[value.resourceID]
            {
                return known.inbox
            }
            let starts =
                pending.values.filter { [.screenStart, .audioStart].contains($0.operation) }.count
                + abandonedStarts.values.filter { [.screenStart, .audioStart].contains($0.operation) }.count
            guard !closed, starts > provisional.count else { throw GatewayError.wrongRoute }
            let inbox = GatewayInbox(quarantineBudget: 8 * 1024 * 1024, opaqueBudget: opaqueBudget)
            if !pending.values.contains(where: { [.screenStart, .audioStart].contains($0.operation) }) {
                inbox.retireConsumer()
            }
            provisional[value.resourceID] = (route, inbox)
            return inbox
        }
        do { try inbox.offer(value) } catch {
            if error as? GatewayError == .sequence, let rejection = inbox.takeSequenceRejection() {
                let observer = lock.withLock { sequenceObserver }
                observer?(rejection)
            }
            inbox.close(error)
            throw error
        }
        return true
    }
    public func receiveSharedResult(_ result: V2GatewayResult, route: String) throws {
        _ = try receive(
            V2OpenedRecord(
                kind: .screenControl, counter: 0,
                plaintext: V2JSON.encode(result)), route: route)
    }
    public func receiveSharedControlFailure(_ id: String, route: String, error: Error) {
        guard lock.withLock({ pending[id]?.route == route && pending[id]?.operation == .screenControl }) else { return }
        fail(id, error)
    }
    public func closeSharedControls(resourceID: String, route: String) {
        let ids = lock.withLock {
            pending.filter {
                $0.value.route == route && $0.value.resourceID == resourceID && $0.value.operation == .screenControl
            }.map(\.key)
        }
        ids.forEach { fail($0, GatewayError.closed) }
    }
    public func receiveSharedMedia(_ media: GatewayMedia, route: String) throws {
        _ = try receive(
            V2OpenedRecord(
                kind: .screenData, counter: 0,
                plaintext: media.encoded()), route: route, receivedAt: media.receivedAt)
    }
    private func discardUnclaimedMedia(route: String) {
        let startsRemain = pending.values.contains { [.screenStart, .audioStart].contains($0.operation) }
        if !startsRemain {
            for (id, value) in provisional {
                provisional[id] = nil
                value.inbox.close()
            }
        }
    }
    public func close(route: String? = nil) {
        guard route == nil else { return }
        let (requests, streams) = lock.withLock {
            closed = true
            retired.removeAll()
            let requests = pending
            var streams = resources.mapValues { (route: $0.route, inbox: $0.inbox) }
            streams.merge(provisional) { current, _ in current }
            pending.removeAll()
            resources.removeAll()
            provisional.removeAll()
            abandonedStarts.removeAll()
            return (requests, streams)
        }
        requests.values.forEach { $0.finish(.failure(GatewayError.closed)) }
        streams.values.forEach { $0.inbox.close() }
    }
}

public enum GatewayPhysicalPath: Equatable, Sendable {
    case directUDP, relayedUDP, publicRelay, localRelay, localC2, localNetworkC2
    public var isLocalC2: Bool { self == .localC2 || self == .localNetworkC2 }
}

public typealias GatewayPathObserver =
    @Sendable (@escaping @Sendable (GatewayPhysicalPath?) -> Void) -> (@Sendable () -> Void)

public struct GatewayConnection: Sendable {
    public let route: String
    public let router: GatewayRouter
    public let capabilities: Set<String>
    public let send: @Sendable (Data) async throws -> Void
    public let physicalPath: @Sendable () async -> GatewayPhysicalPath?
    public let observePhysicalPath: GatewayPathObserver?
    public let logicalSessionAlive: (@Sendable () async -> Bool)?
    public let localTransportDiagnostics: @Sendable () async -> [String: String]?
    private let signalSender: (@Sendable (Data) async throws -> Void)?
    public var supportsRealtimeSignaling: Bool { signalSender != nil }
    private var realtimeControl: GatewayRealtimeControl?
    public init(
        route: String, router: GatewayRouter, capabilities: Set<String> = [],
        physicalPath: @escaping @Sendable () async -> GatewayPhysicalPath? = { nil },
        observePhysicalPath: GatewayPathObserver? = nil,
        logicalSessionAlive: (@Sendable () async -> Bool)? = nil,
        localTransportDiagnostics: @escaping @Sendable () async -> [String: String]? = { nil },
        signalSender: (@Sendable (Data) async throws -> Void)? = nil,
        send: @escaping @Sendable (Data) async throws -> Void
    ) {
        self.route = route
        self.router = router
        self.capabilities = capabilities
        self.send = send
        self.physicalPath = physicalPath
        self.observePhysicalPath = observePhysicalPath
        self.logicalSessionAlive = logicalSessionAlive
        self.localTransportDiagnostics = localTransportDiagnostics
        self.signalSender = signalSender
    }
    public func withRealtimeControl(_ control: GatewayRealtimeControl) -> GatewayConnection {
        var copy = self
        copy.realtimeControl = control
        return copy
    }
    private func sender(for operation: V2GatewayOperation) -> @Sendable (Data) async throws -> Void {
        guard operation.operation == .screenControl, let realtimeControl else { return send }
        return { try await realtimeControl.send(operation, encoded: $0) }
    }
    public func request(
        _ operation: V2HelperOperation, resourceID: String? = nil,
        parameters: [String: V2JSONValue] = [:], timeout: Duration = .seconds(10),
        rawVideo: RawVideoBuffer? = nil, timing: GatewayResponseTiming? = nil
    ) async throws -> V2GatewayResult {
        let required: String?
        switch operation {
        case .guardAcquire, .guardRenew, .guardRelease: required = "remoteGuardV1"
        case .screenQuality: required = "screenAdaptationV1"
        case .updateCleanup: required = "updateCleanupV1"
        default: required = nil
        }
        if let required, !capabilities.contains(required) { throw V2Error.capabilityRequired }
        if operation == .screenQuality, parameters["maxSize"] != nil || parameters["requestKeyFrame"] != nil,
            !capabilities.contains("screenResolutionV1")
        {
            throw V2Error.capabilityRequired
        }
        if operation == .screenStart {
            let fields: Set<String> = [
                "maxSize", "maxFps", "bitRate", "codec", "audio", "guard",
                "media", "captureToken", "captureBackend", "control",
            ]
            guard Set(parameters.keys).isSubset(of: fields),
                parameters["media"] == nil || parameters["media"] == .string("google-video-v1")
                    || parameters["media"] == .string(RawVideoBuffer.resumeFormat),
                parameters["captureBackend"] == nil || parameters["captureBackend"] == .string("projection"),
                parameters["control"] == nil || parameters["control"] == .string(GatewayRealtimeControl.format)
            else { throw GatewayError.unsupportedProfile }
            let resume = parameters["media"] == .string(RawVideoBuffer.resumeFormat)
            if resume {
                guard capabilities.contains(RawVideoBuffer.resumeCapability), let rawVideo else {
                    throw V2Error.capabilityRequired
                }
                rawVideo.enableResumption()
            }
            if parameters["media"] != nil, !resume, !capabilities.contains(RealtimeScreenSignal.capability) {
                throw V2Error.capabilityRequired
            }
            if parameters["captureBackend"] != nil, !capabilities.contains("compositedCaptureV1") {
                throw V2Error.capabilityRequired
            }
            if parameters["control"] != nil, !capabilities.contains(GatewayRealtimeControl.capability) {
                throw V2Error.capabilityRequired
            }
        }
        if operation == .screenQuality,
            !Set(parameters.keys).isSubset(of: ["bitRate", "maxSize", "requestKeyFrame"])
        {
            throw GatewayError.unsupportedProfile
        }
        let command = try V2GatewayOperation(
            requestID: UUID().uuidString.lowercased(), operation: operation,
            resourceID: resourceID, parameters: parameters)
        return try await router.request(
            command, route: route, timeout: timeout, rawVideo: rawVideo, timing: timing,
            send: sender(for: command))
    }
    public func sendControl(
        _ bytes: Data, resourceID: String,
        timeout: Duration = .seconds(10)
    ) async throws -> GatewayControlAcknowledgement {
        let largePaste = bytes.count > 2048
        if largePaste {
            guard bytes.count <= ProtocolLimits.maxClipboardBytes, bytes.first == 9,
                bytes[bytes.startIndex + 9] == 1
            else { throw V2Error.size }
        }
        let command = try V2GatewayOperation(
            requestID: UUID().uuidString.lowercased(), operation: .screenControl,
            resourceID: resourceID, parameters: ["data": .string(bytes.base64EncodedString())])
        return try await router.sendControl(
            command, route: route, timeout: timeout, send: largePaste ? send : sender(for: command))
    }
    public func sendSharedControl(_ operation: V2GatewayOperation) async throws -> GatewayControlAcknowledgement {
        try await router.sendControl(operation, route: route, timeout: .seconds(10), send: sender(for: operation))
    }
    public func inbox(_ id: String) throws -> GatewayInbox { try router.inbox(id, route: route) }
    public func ownsLiveResource(_ id: String) -> Bool { router.ownsLiveResource(id, route: route) }
    public func retireConsumer(_ id: String) throws { try router.retireConsumer(id, route: route) }
    public func signal(_ value: GoogleScreenMediaSignal) async throws {
        guard capabilities.contains(RealtimeScreenSignal.capability), let signalSender,
            let id = value.resourceID
        else { throw V2Error.capabilityRequired }
        guard try router.acceptsRealtimeSignal(resourceID: id, route: route) else { throw GatewayError.closed }
        let envelope = try RelayEnvelope(kind: .screenSignal, payload: value)
        let bytes = try JSONEncoder().encode(envelope)
        _ = try RealtimeScreenSignal.envelope(bytes, sender: .mac)
        try await signalSender(bytes)
    }
}
