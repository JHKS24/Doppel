import Darwin
import Foundation

public struct LocalBridgeFailure: Sendable, Equatable {
    public enum Stage: Int64, Sendable {
        case start = 1, transportRead = 2, framing = 3, channel = 4, bootstrapWrite = 5
        case bulkReceive = 6, gatewayReceive = 7, nativeReceive = 8, controlReceive = 9
        case receiveOther = 10, write = 11, handshake = 12, contextClosed = 13, statusPoll = 14, screenLivenessProbe =
            15
    }
    public enum Reason: Int64, Sendable {
        case other = 0, size = 1, readDeadline = 2, writeDeadline = 3, closed = 4
        case sequence = 5, wrongRoute = 6, authentication = 7, invalid = 8, busy = 9
        case connectDeadline = 10, handshakeDeadline = 11, truncatedFrame = 12
        case rekey = 13, timeout = 14, staleObservation = 15, expired = 16
    }
    public let stage: Stage
    public let reason: Reason
    public var code: Int64 { 9_700_000 + stage.rawValue * 100 + reason.rawValue }
    public init(stage: Stage, error: Error) {
        self.stage = stage
        switch error {
        case V2Error.size: reason = .size
        case NativeLANBridgeError.readDeadline: reason = .readDeadline
        case NativeLANBridgeError.writeDeadline: reason = .writeDeadline
        case NativeLANBridgeError.closed, V2Error.closed, GatewayError.closed, ProductError.notConnected:
            reason = .closed
        case GatewayError.sequence, V2Error.replay: reason = .sequence
        case GatewayError.wrongRoute, ProductError.changedDevice: reason = .wrongRoute
        case V2Error.authentication, ConnectionEngineError.authentication: reason = .authentication
        case V2Error.invalid, NativeLANBridgeError.addressScope: reason = .invalid
        case V2Error.busy, NativeLANBridgeError.busy: reason = .busy
        case NativeLANBridgeError.connectDeadline: reason = .connectDeadline
        case NativeLANBridgeError.handshakeDeadline, V2Error.handshakeTimeout: reason = .handshakeDeadline
        case NativeLANBridgeError.truncatedFrame: reason = .truncatedFrame
        case V2Error.rekeyRequired: reason = .rekey
        case CommandRunnerError.timeout, GatewayError.timedOut, BulkTransferError.timedOut,
            ConnectionEngineError.waiting:
            reason = .timeout
        case ConnectionEngineError.staleObservation: reason = .staleObservation
        case V2Error.expired: reason = .expired
        default: reason = .other
        }
    }
}

public protocol LocalBridgeTransport: Sendable {
    func start() async throws
    func useSessionHandshakeDeadline() async
    func read() async throws -> Data
    func write(_ bytes: Data) async throws
    func close() async
}

extension LocalBridgeTransport {
    public func useSessionHandshakeDeadline() async {}
}

final class LocalBridgeByteQueue: @unchecked Sendable {
    private let lock = NSCondition()
    private var chunks = RelayFIFO<Data>()
    private var bytes = 0
    private var highWater = 0
    private var waiter: CheckedContinuation<Data, Error>?
    private var failure: Error?
    let limit: Int
    init(limit: Int = 1_474_672) { self.limit = limit }
    var queuedBytes: Int { lock.withLock { bytes } }
    var highWaterBytes: Int { lock.withLock { highWater } }
    func offer(_ data: Data) { _ = offer(data, waitingForCapacity: false) }
    @discardableResult func offerWaiting(_ data: Data) -> Bool { offer(data, waitingForCapacity: true) }
    private func offer(_ data: Data, waitingForCapacity: Bool) -> Bool {
        lock.lock()
        while waitingForCapacity, failure == nil, data.count <= limit, data.count > limit - bytes { lock.wait() }
        guard failure == nil else {
            lock.unlock()
            return false
        }
        guard !data.isEmpty else {
            lock.unlock()
            endOfStream()
            return false
        }
        guard data.count <= limit - bytes else {
            failure = V2Error.size
            chunks.removeAll()
            bytes = 0
            let old = waiter
            waiter = nil
            lock.unlock()
            old?.resume(throwing: V2Error.size)
            return false
        }
        highWater = max(highWater, bytes + data.count)
        RelayRuntimeMetrics.shared.record("bridge.queuedBytes", maximum: Double(highWater))
        if let waiter {
            self.waiter = nil
            lock.unlock()
            waiter.resume(returning: data)
        } else {
            bytes += data.count
            chunks.append(data)
            lock.unlock()
        }
        return true
    }
    func next() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if !chunks.isEmpty {
                let data = chunks.removeFirst()
                bytes -= data.count
                lock.broadcast()
                lock.unlock()
                continuation.resume(returning: data)
            } else if let failure {
                lock.unlock()
                continuation.resume(throwing: failure)
            } else if waiter != nil {
                lock.unlock()
                continuation.resume(throwing: V2Error.busy)
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }
    private func endOfStream() {
        lock.lock()
        if failure == nil { failure = ProductError.notConnected }
        lock.broadcast()
        let old = waiter
        waiter = nil
        lock.unlock()
        old?.resume(throwing: ProductError.notConnected)
    }
    func finish(_ error: Error) {
        lock.lock()
        if failure == nil { failure = error }
        lock.broadcast()
        let old = waiter
        waiter = nil
        chunks.removeAll()
        bytes = 0
        lock.unlock()
        old?.resume(throwing: error)
    }
}

public struct LocalBridgeFrameDecoder: Sendable {
    public static let maximumFrameBytes = 737_336
    private var buffer = Data()
    public init() {}
    internal var bufferedBytes: Int { buffer.count }
    public mutating func append(_ bytes: Data, preserveHeader: Bool = false) throws -> [Data] {
        buffer.append(bytes)
        var frames: [Data] = []
        var consumed = 0
        while buffer.count - consumed >= 4 {
            let size = buffer[consumed..<(consumed + 4)].reduce(0) { ($0 << 8) | Int($1) }
            guard size >= 8, size <= Self.maximumFrameBytes else { throw V2Error.size }
            guard buffer.count - consumed >= size + 4 else { break }
            let start = preserveHeader ? consumed : consumed + 4
            frames.append(buffer.subdata(in: start..<(consumed + size + 4)))
            consumed += size + 4
        }
        if consumed > 0 { buffer = buffer.subdata(in: consumed..<buffer.endIndex) }
        return frames
    }
    public static func encode(_ frame: Data) throws -> Data {
        guard (8...maximumFrameBytes).contains(frame.count) else { throw V2Error.size }
        return V2Bytes.be(UInt64(frame.count), count: 4) + frame
    }
}

actor LocalBridgeProcess: LocalBridgeTransport {
    private let adbURL: URL
    private let serial: String
    private let pairingID: String
    private let queue = LocalBridgeByteQueue()
    nonisolated var queuedBytes: Int { queue.queuedBytes }
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var clientToken: UUID?
    private let clientLifetime: ADBClientLifetime
    private let writer = DispatchQueue(label: "local.androidrelay.secure-bridge.write")
    private let reader = DispatchQueue(label: "local.androidrelay.secure-bridge.read")
    private let prepareLaunch: @Sendable (URL) async throws -> Void
    init(
        adbURL: URL, serial: String, pairingID: String, clientLifetime: ADBClientLifetime = .shared,
        prepareLaunch: @escaping @Sendable (URL) async throws -> Void = {
            try await ADBServerStartupGate.prepare(executableURL: $0)
        }
    ) {
        self.adbURL = adbURL
        self.serial = serial
        self.pairingID = pairingID
        self.clientLifetime = clientLifetime
        self.prepareLaunch = prepareLaunch
    }
    static func launchEnvironment(identity: RelayIdentity, inherited: [String: String]) -> [String: String] {
        identity.adbEnvironment(inherited)
    }
    func start() async throws {
        let adb = ADBClient(executableURL: adbURL, runner: LiveCommandRunner())
        let operation = try await adb.localBridgeBootstrapOperation(serial: serial, pairingID: pairingID)
        let args = try await adb.secureHelperArguments(serial: serial, operation: operation)
        try await prepareLaunch(adbURL)
        try Task.checkCancellation()
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = adbURL
        process.arguments = args
        process.environment = Self.launchEnvironment(identity: .current, inherited: ProcessInfo.processInfo.environment)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        self.process = process
        self.input = input.fileHandleForWriting
        self.output = output.fileHandleForReading
        do {
            try process.run()
            clientToken = clientLifetime.insert(process)
        } catch {
            await close()
            throw error
        }
        input.fileHandleForReading.closeFile()
        output.fileHandleForWriting.closeFile()
        let queue = queue
        let handle = output.fileHandleForReading
        reader.async {
            while autoreleasepool(invoking: { queue.offerWaiting(handle.availableData) }) {}
        }
        RelayRuntimeMetrics.shared.record("process.bridge.adb")
    }
    static func carrier(serial: String) -> String {
        serial.contains(":") || serial.hasSuffix("._adb-tls-connect._tcp") ? "wireless-adb" : "usb"
    }
    static func operation(pairingID: String, carrier: String? = nil) throws -> String {
        guard let uuid = UUID(uuidString: pairingID), uuid.uuidString.lowercased() == pairingID else {
            throw V2Error.invalid
        }
        guard carrier == nil || carrier == "usb" || carrier == "wireless-adb" else { throw V2Error.invalid }
        return "--secure-v2 " + pairingID + (carrier.map { " " + $0 } ?? "")
    }
    func read() async throws -> Data {
        do { return try await queue.next() } catch ProductError.notConnected {
            guard let process else { throw ProductError.notConnected }
            for _ in 0..<20 where process.isRunning { try await Task.sleep(for: .milliseconds(10)) }
            if !process.isRunning, process.terminationReason == .exit, process.terminationStatus == 3 {
                throw ConnectionEngineError.pairingMissing
            }
            throw ProductError.notConnected
        }
    }
    func write(_ bytes: Data) async throws {
        guard let input else { throw ProductError.notConnected }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writer.async {
                do {
                    try input.write(contentsOf: bytes)
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
    func close() async {
        queue.finish(ProductError.notConnected)
        output?.readabilityHandler = nil
        let lifetime = clientLifetime
        let token = clientToken
        if let process {
            process.terminationHandler = { _ in lifetime.remove(token) }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            } else {
                process.terminationHandler = nil
                lifetime.remove(token)
            }
        } else {
            lifetime.remove(token)
        }
        clientToken = nil
        let input = self.input
        let output = self.output
        self.input = nil
        self.output = nil
        process = nil
        await withCheckedContinuation { continuation in
            writer.async {
                try? input?.close()
                continuation.resume()
            }
        }
        await withCheckedContinuation { continuation in
            reader.async {
                try? output?.close()
                continuation.resume()
            }
        }
    }
}

public protocol LocalProductRequestTransport: Sendable {
    func product(_ request: ProductRequest, adbURL: URL, serial: String, timeout: TimeInterval) async throws -> Data
}

private final class LocalCallRouteLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var open = true
    var isOpen: Bool { lock.withLock { open } }
    func close() { lock.withLock { open = false } }
}

public struct LocalCallObservation: Sendable {
    public let serial: String
    public let deviceID: String?
    public let observedAt: Date
    private let context: RelaySessionContext
    private let physicalIsCurrent: @Sendable () -> Bool
    private let currentAuthority: @Sendable () -> Bool
    private let event: V2Event
    private let receivedAt: TimeInterval
    init(
        serial: String, context: RelaySessionContext, physicalIsCurrent: @escaping @Sendable () -> Bool,
        currentAuthority: @escaping @Sendable () -> Bool, event: V2Event, receivedAt: TimeInterval
    ) {
        self.serial = serial
        self.context = context
        self.physicalIsCurrent = physicalIsCurrent
        self.currentAuthority = currentAuthority
        self.event = event
        self.receivedAt = receivedAt
        deviceID = context.credentials.device.deviceID
        observedAt = Date(timeIntervalSince1970: Double(event.observation.observedAtMs) / 1_000)
    }
    public func accept() throws -> ProductCallState? {
        guard currentAuthority(), context.permitsApplicationTraffic,
            physicalIsCurrent() || context.hasPhysicalRoutes,
            context.channel.negotiatedCapabilities.contains("sequencedSnapshots"),
            event.observation.domain == .calls
        else { return nil }
        try CallWireObservation.validate(event.payload, observation: event.observation)
        let value = try JSONDecoder().decode(ProductCallState.self, from: JSONEncoder().encode(event.payload))
        guard try context.consider(event.observation, receivedAt: receivedAt) == .applyFresh else { return nil }
        return value
    }
}

final class LocalBridgeBootstrapProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var phase: RequestFailureContext.Reason = .bootstrapTimeout
    var timeoutReason: RequestFailureContext.Reason { lock.withLock { phase } }
    func awaitingC2() { lock.withLock { phase = .c2Timeout } }
}

public actor LocalBridgePool: LocalClipboardSessionLeasing {
    public static let shared = LocalBridgePool()
    public typealias Factory = @Sendable (URL, String) -> any LocalBridgeTransport
    private let registry: RelaySessionRegistry
    private var macControl: (any MacControlRequestHandling)?
    public func setMacControlHandler(_ handler: (any MacControlRequestHandling)?) { macControl = handler }
    private func controlHandler() -> (any MacControlRequestHandling)? { macControl }
    private let factory: Factory?
    private let now: @Sendable () -> TimeInterval
    private let bootstrapTimeout: Duration
    private let diagnosticObserver: (@Sendable (V2Diagnostic) -> Void)?
    private struct Entry: Sendable {
        let generation = UUID()
        let owner: UUID
        let validity: LocalProductLeaseValidity
        let task: Task<LocalBridgeSession, Error>
        let bootstrap: LocalBridgeBootstrapProgress
        let context: RelaySessionContext
    }
    private var sessionRetirement: Task<Void, Never>?
    private var sessions: [String: Entry] = [:]
    private var generations: [String: UUID] = [:]
    private var deviceIDs: [String: String] = [:]
    private var failures:
        [String: (attempts: Int, at: TimeInterval, category: String, credentials: RelayPairingCredentials)] = [:]
    private var changeListeners: [UUID: AsyncStream<String>.Continuation] = [:]
    private var statusObserver: (@Sendable (RelaySessionContext, String, ProductStatus) async -> Void)?
    public func setStatusObserver(
        _ observer: @escaping @Sendable (RelaySessionContext, String, ProductStatus) async -> Void
    ) {
        statusObserver = observer
    }
    private var callObservers: [UUID: @Sendable (LocalCallObservation) async -> Void] = [:]
    private var peerCloseObserver: (@Sendable (LocalSessionCloseNotice) async -> Void)?
    public func setAuthenticatedPeerCloseObserver(_ observer: (@Sendable (LocalSessionCloseNotice) async -> Void)?) {
        peerCloseObserver = observer
    }
    private func deliverPeerClose(_ notice: LocalSessionCloseNotice) async {
        await peerCloseObserver?(notice)
    }
    public init(
        registry: RelaySessionRegistry = .shared,
        factory: Factory? = nil,
        now: @escaping @Sendable () -> TimeInterval = V2MonotonicClock.now,
        bootstrapTimeout: Duration = .seconds(10),
        diagnosticObserver: (@Sendable (V2Diagnostic) -> Void)? = nil
    ) {
        self.registry = registry
        self.factory = factory
        self.bootstrapTimeout = bootstrapTimeout
        self.now = now
        self.diagnosticObserver = diagnosticObserver
    }
    public func changes() -> AsyncStream<String> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
        changeListeners[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.removeListener(id) } }
        return stream
    }
    private func removeListener(_ id: UUID) { changeListeners[id] = nil }
    public func observeCalls(_ handler: @escaping @Sendable (LocalCallObservation) async -> Void) -> UUID {
        let id = UUID()
        callObservers[id] = handler
        return id
    }
    public func removeCallObserver(_ id: UUID) { callObservers[id] = nil }
    private func deliverCall(_ observation: LocalCallObservation) async {
        for handler in Array(callObservers.values) { await handler(observation) }
    }
    public func diagnostics() -> String {
        "bridge.sessions=\(sessions.count) failures=\(failures.count) plaintextFallbacks=0"
    }
    public func clearUnsupportedFailure(serial: String) {
        if failures[serial]?.category == "unsupported" { failures[serial] = nil }
    }
    public func failureDiagnostics(serial: String) -> (category: String, attempts: Int, ageSeconds: Int)? {
        guard let failure = failures[serial] else { return nil }
        return (failure.category, failure.attempts, Int(max(0, now() - failure.at)))
    }
    public func liftPhoneHold(adbURL: URL, serial: String, deviceID: String) async throws {
        let context = try registry.phoneResumeContext(deviceID: deviceID)
        let transport =
            factory?(adbURL, serial)
            ?? LocalBridgeProcess(adbURL: adbURL, serial: serial, pairingID: context.credentials.pairingID)
        try await liftPhoneHold(context: context, transport: transport, serial: serial, deviceID: deviceID)
    }
    public func liftPhoneHold(transport: any LocalBridgeTransport, deviceID: String) async throws {
        let context = try registry.phoneResumeContext(deviceID: deviceID)
        try await liftPhoneHold(context: context, transport: transport, serial: nil, deviceID: deviceID)
    }
    private func liftPhoneHold(
        context: RelaySessionContext, transport: any LocalBridgeTransport,
        serial: String?, deviceID: String
    ) async throws {
        let session = LocalBridgeSession(
            context: context, owner: context.owner, transport: transport, serial: serial,
            onCall: { _ in }, allowsPhoneResume: true)
        do {
            try await session.start()
            if let native = transport as? NativeLANBridgeTransport {
                try await native.finishCandidateHandshakeDeadline()
            }
            guard context.channel.negotiatedCapabilities.contains("remoteResumeV1") else {
                throw V2Error.capabilityRequired
            }
            let reply = try await context.request(ProductRequest(action: "resumeSharing", target: deviceID), timeout: 3)
            struct Receipt: Decodable { let accepted: Bool }
            guard try reply.decode(Receipt.self).accepted else { throw GatewayError.rejected(.permission) }
            await session.stop()
            context.close()
            registry.phoneResumed(deviceID: deviceID)
        } catch {
            await session.stop()
            context.close()
            throw error
        }
    }
    public func request(
        adbURL: URL, serial: String, frame: Data, cacheKey: String? = nil,
        timeout: TimeInterval = 30, maximumCacheAge: TimeInterval? = nil
    ) async throws -> Data? {
        struct Input: Decodable {
            let kind: String
            let request: ProductRequest
        }
        guard let value = try? JSONDecoder().decode(Input.self, from: frame), value.kind == "product" else {
            throw ConnectionEngineError.phoneUpdateRequired
        }
        return try await product(value.request, adbURL: adbURL, serial: serial, timeout: timeout)
    }
    public func product(_ request: ProductRequest, adbURL: URL, serial: String, timeout: TimeInterval = 30) async throws
        -> Data
    {
        try Task.checkCancellation()
        guard timeout.isFinite, timeout > 0,
            let budget = RequestTimeBudget(timeout: timeout, now: V2MonotonicClock.now())
        else { throw V2Error.invalid }

        let key = adbURL.path + "|" + serial
        let (entry, ready) = try await acquireReadyEntry(
            adbURL: adbURL, serial: serial, target: request.target,
            timeout: budget.remaining(at: V2MonotonicClock.now()))
        var session: LocalBridgeSession?
        do {
            session = ready
            let result = try await ready.request(request, timeout: timeout)
            if generations[key] == entry.generation { failures[serial] = nil }
            return result
        } catch {
            if await session?.isAlive == true { throw error }
            await failedEntry(entry, key: key, serial: serial, error: error)
            throw error
        }
    }
    private func acquireReadyEntry(
        adbURL: URL, serial: String, target: String = "", timeout: TimeInterval = 30,
        freshBootstrap: Bool = false
    ) async throws -> (Entry, LocalBridgeSession) {
        let key = adbURL.path + "|" + serial
        guard let budget = RequestTimeBudget(timeout: timeout, now: V2MonotonicClock.now()) else {
            throw V2Error.invalid
        }
        for attempt in 0...1 {
            let entry = try acquireEntry(adbURL: adbURL, serial: serial, target: target, freshBootstrap: freshBootstrap)
            let result: Result<LocalBridgeSession, Error>
            do {
                result = try await withOperationDeadline(
                    timeout: .seconds(budget.remaining(at: V2MonotonicClock.now()))
                ) {
                    await entry.task.result
                }
            } catch V2Error.expired {
                RequestFailureContext.current?.mark(entry.bootstrap.timeoutReason)
                throw CommandRunnerError.timeout
            }
            do { return (entry, try result.get()) } catch {
                let restartedPeer = error as? V2Error == .handshakeRequired && entry.context.ready
                await failedEntry(entry, key: key, serial: serial, error: error)
                guard attempt == 0, restartedPeer else { throw error }
                try Task.checkCancellation()
            }
        }
        throw ProductError.notConnected
    }
    private func acquireEntry(adbURL: URL, serial: String, target: String, freshBootstrap: Bool = false) throws -> Entry
    {
        if freshBootstrap { failures[serial] = nil }
        if let failure = failures[serial] {
            let current = registry.localCredentials(serial: serial, target: target)
            if current?.pairingID != failure.credentials.pairingID
                || current?.device.configuration != failure.credentials.device.configuration
            {
                failures[serial] = nil
            } else if failure.category == "authentication" {
                throw ConnectionEngineError.authentication
            } else if failure.category == "unsupported", now() - failure.at < 30 {
                throw ConnectionEngineError.phoneUpdateRequired
            }
        }
        let key = adbURL.path + "|" + serial
        let entry: Entry
        if let existing = sessions[key] {
            entry = existing
        } else {
            let owner = UUID()
            let context = try registry.localSession(
                serial: serial, target: target, owner: owner, freshBootstrap: freshBootstrap)
            let transport =
                factory?(adbURL, serial)
                ?? LocalBridgeProcess(adbURL: adbURL, serial: serial, pairingID: context.credentials.pairingID)
            let bootstrap = LocalBridgeBootstrapProgress()
            let validity = LocalProductLeaseValidity()
            let observer: (@Sendable (V2Diagnostic) -> Void)?
            if let current = diagnosticObserver {
                observer = { [registry] diagnostic in
                    guard validity.isValid, registry.isCurrent(context) else { return }
                    current(diagnostic)
                }
            } else {
                observer = nil
            }
            let bootstrapTimeout = self.bootstrapTimeout
            let task = Task {
                let session = LocalBridgeSession(
                    context: context, owner: owner, transport: transport, serial: serial,
                    bootstrapProgress: bootstrap,
                    controlHandler: { [weak self] in await self?.controlHandler() },
                    permitsControl: { [registry] in registry.isCurrent(context) },
                    onCall: { [weak self] observation in await self?.deliverCall(observation) },
                    onStatus: { [weak self] status, _ in await self?.statusObserver?(context, serial, status) },
                    peerCloseObserver: { [weak self] notice in await self?.deliverPeerClose(notice) },
                    currentAuthority: { [registry] in registry.isCurrentAuthority(context) },
                    physicalCloseObserver: { [weak self] in
                        await self?.carrierClosed(key: key, owner: owner, serial: serial)
                    },
                    diagnosticObserver: observer,
                    phoneResumed: { [registry, weak context] in
                        guard let context, let device = context.credentials.device.deviceID else { return }
                        registry.phoneResumed(deviceID: device, from: context)
                    })
                do {
                    try await withOperationDeadline(timeout: bootstrapTimeout) { try await session.start() }
                } catch {
                    await session.stop(error)
                    if case V2Error.expired = error { throw CommandRunnerError.timeout }
                    throw error
                }
                return session
            }
            entry = Entry(owner: owner, validity: validity, task: task, bootstrap: bootstrap, context: context)
            sessions[key] = entry
            generations[key] = entry.generation
            deviceIDs[key] = context.credentials.device.id
        }
        return entry
    }
    private func carrierClosed(key: String, owner: UUID, serial: String) {
        guard sessions[key]?.owner == owner else { return }
        sessions[key]?.validity.revoke()
        sessions[key] = nil
        deviceIDs[key] = nil
        changeListeners.values.forEach { $0.yield(serial) }
    }
    private func failedEntry(_ entry: Entry, key: String, serial: String, error: Error) async {
        guard generations[key] == entry.generation else { return }
        entry.validity.revoke()
        sessions[key] = nil
        deviceIDs[key] = nil
        entry.task.cancel()
        await retire([entry], error: error)
        if !(error is CancellationError), generations[key] == entry.generation {
            let failure = ConnectionFailure.classify(error)
            let category =
                failure == .authentication ? "authentication" : failure == .unsupported ? "unsupported" : "transient"
            failures[serial] = (
                min(3, (failures[serial]?.attempts ?? 0) + 1), now(), category, entry.context.credentials
            )
            changeListeners.values.forEach { $0.yield(serial) }
        }
    }
    public func clipboardLease(adbURL: URL, serial: String) async throws -> LocalClipboardSessionLease {
        let key = adbURL.path + "|" + serial
        let (entry, session) = try await acquireReadyEntry(adbURL: adbURL, serial: serial)
        guard sessions[key]?.generation == entry.generation, entry.validity.isValid else {
            throw ProductError.changedDevice
        }
        let registry = registry
        let validity = entry.validity
        let context = session.context
        let lease = try await session.clipboardLease(
            entryGeneration: entry.generation,
            current: { validity.isValid && registry.isCurrent(context) })
        try lease.validate()
        return lease
    }
    public func pairingIdentity(adbURL: URL, serial: String) async throws -> String {
        let key = adbURL.path + "|" + serial
        let (task, session) = try await acquireReadyEntry(adbURL: adbURL, serial: serial)
        guard sessions[key]?.generation == task.generation, task.validity.isValid else {
            throw ProductError.changedDevice
        }
        return session.context.credentials.pairingID
    }
    public func bulkConnection(adbURL: URL, serial: String, transferID: String) async throws -> BulkTransferConnection?
    {
        let key = adbURL.path + "|" + serial
        let (task, session) = try await acquireReadyEntry(adbURL: adbURL, serial: serial)
        guard sessions[key]?.generation == task.generation, task.validity.isValid else {
            throw ProductError.changedDevice
        }
        let result = try await session.bulkConnection(transferID)
        guard sessions[key]?.generation == task.generation, task.validity.isValid else {
            throw ProductError.changedDevice
        }
        return result
    }
    public func permissionRequestTransport(adbURL: URL, serial: String) async throws -> PermissionRequestTransport {
        let key = adbURL.path + "|" + serial
        guard let entry = sessions[key], entry.validity.isValid else { throw ProductError.notConnected }
        let ready = try await withOperationDeadline(timeout: .seconds(5)) { try await entry.task.value }
        guard sessions[key]?.generation == entry.generation, entry.validity.isValid else {
            throw ProductError.changedDevice
        }
        return try await ready.permissionRequestTransport(valid: { entry.validity.isValid })
    }
    public func gatewayConnection(
        adbURL: URL, serial: String, timeout: TimeInterval = 30,
        freshBootstrap: Bool = false, target: String = ""
    ) async throws -> GatewayConnection {
        try Task.checkCancellation()
        guard timeout.isFinite, timeout > 0 else { throw V2Error.invalid }
        let key = adbURL.path + "|" + serial
        if freshBootstrap, let previous = sessions[key] {
            previous.validity.revoke()
            sessions[key] = nil
            deviceIDs[key] = nil
            await retire([previous])
            try Task.checkCancellation()
        }
        let (entry, ready) = try await acquireReadyEntry(
            adbURL: adbURL, serial: serial, target: target,
            timeout: timeout, freshBootstrap: freshBootstrap)
        var session: LocalBridgeSession?
        do {
            session = ready
            try Task.checkCancellation()
            let result = try await ready.gatewayConnection()
            try Task.checkCancellation()
            failures[serial] = nil
            return result
        } catch {
            if await session?.isAlive == true { throw error }
            await failedEntry(entry, key: key, serial: serial, error: error)
            throw error
        }
    }
    public func closeAll(waitForRetirement: Bool = true) async {
        let old = sessions
        sessions.removeAll()
        deviceIDs.removeAll()
        failures.removeAll()
        generations.removeAll()
        old.values.forEach {
            $0.validity.revoke()
            $0.context.physicalRouteClosed($0.owner)
            $0.task.cancel()
        }
        if waitForRetirement { await retire(Array(old.values)) } else { Task { await retire(Array(old.values)) } }
    }
    public func physicalRouteOwner(adbURL: URL, serial: String) throws -> UUID {
        guard let entry = sessions[adbURL.path + "|" + serial], entry.validity.isValid,
            entry.context.hasPhysicalRoute(entry.owner)
        else { throw ProductError.notConnected }
        return entry.owner
    }
    private func retire(_ entries: [Entry], error: Error = ProductError.notConnected) async {
        entries.forEach { $0.task.cancel() }
        let earlier = sessionRetirement
        let closing = Task {
            await earlier?.value
            for entry in entries {
                if let session = try? await entry.task.value { await session.stop(error) }
            }
        }
        sessionRetirement = closing
        await closing.value
    }
    public func close(deviceID: String) async {
        failures = failures.filter {
            $0.value.credentials.device.id != deviceID && $0.value.credentials.device.deviceID != deviceID
        }
        let keys = sessions.filter {
            $0.value.context.credentials.device.id == deviceID
                || $0.value.context.credentials.device.deviceID == deviceID
        }.map(\.key)
        for key in keys {
            guard let entry = sessions.removeValue(forKey: key) else { continue }
            entry.validity.revoke()
            deviceIDs[key] = nil
            generations[key] = nil
            await retire([entry])
        }
    }
}

extension RelaySessionContext {
    func deviceStatus(_ snapshot: V2Snapshot, receivedAt: TimeInterval) throws -> (ProductStatus, ProductReadEvidence)?
    {
        guard snapshot.observation.domain == .device else { return nil }
        let snapshot = try expandedSnapshot(snapshot)
        let status = try JSONDecoder().decode(ProductStatus.self, from: JSONEncoder().encode(snapshot.payload))
        guard status.deviceID == credentials.device.deviceID,
            try consider(snapshot.observation, receivedAt: receivedAt, callState: false) == .applyFresh
        else { return nil }
        return (
            status,
            try ProductReadEvidence(observation: snapshot.observation, decision: .applyFresh, receivedAt: receivedAt)
        )
    }
}

internal actor LocalBridgeSession {
    let context: RelaySessionContext
    let owner: UUID
    let transport: any LocalBridgeTransport
    private var decoder = LocalBridgeFrameDecoder()
    private var lanes: RelayLaneWorkers { context.lanes }
    private let writer = RelayPriorityWriter()
    private var reader: Task<Void, Never>?
    private var ready: CheckedContinuation<Void, Error>?
    private var closeHandler: UUID?
    private var closed = false
    private var stopFinished = false
    private var stopWaiters: [CheckedContinuation<Void, Never>] = []
    var isAlive: Bool { !closed && context.ready }
    private let traffic: ApplicationTrafficSource
    private let serial: String?
    private let lifetime = LocalCallRouteLifetime()
    private let onCall: @Sendable (LocalCallObservation) async -> Void
    private let onStatus: (@Sendable (ProductStatus, ProductReadEvidence) async -> Void)?
    private let controlHandler: @Sendable () async -> (any MacControlRequestHandling)?
    private let permitsControl: @Sendable () -> Bool
    private let failureObserver: (@Sendable (LocalBridgeFailure) -> Void)?
    private let physicalCloseObserver: (@Sendable () async -> Void)?
    private let bootstrapProgress: LocalBridgeBootstrapProgress?
    private let diagnosticObserver: (@Sendable (V2Diagnostic) -> Void)?
    private let peerCloseObserver: (@Sendable (LocalSessionCloseNotice) async -> Void)?
    private let currentAuthority: @Sendable () -> Bool
    private let allowsPhoneResume: Bool
    private let phoneResumed: @Sendable () -> Void
    private(set) var lastPhysicalAuthenticatedAt: TimeInterval?
    private var attachingExistingSession = false
    private var controls = MacControlSequenceGate()
    private var nativeReceiver: (@Sendable (V2OpenedRecord, TimeInterval) async throws -> Void)?
    func setNativeReceiver(_ receiver: @escaping @Sendable (V2OpenedRecord, TimeInterval) async throws -> Void) {
        nativeReceiver = receiver
    }
    func sendNativeControlReply(_ reply: RelayEnvelope) async throws {
        guard context.permitsApplicationTraffic else { throw ProductError.notConnected }
        try await sendBulk(JSONEncoder().encode(reply), kind: .macControlReply)
    }
    init(
        context: RelaySessionContext, owner: UUID, transport: any LocalBridgeTransport, serial: String?,
        bootstrapProgress: LocalBridgeBootstrapProgress? = nil,
        controlHandler: @escaping @Sendable () async -> (any MacControlRequestHandling)? = { nil },
        permitsControl: @escaping @Sendable () -> Bool = { false },
        onCall: @escaping @Sendable (LocalCallObservation) async -> Void,
        onStatus: (@Sendable (ProductStatus, ProductReadEvidence) async -> Void)? = nil,
        peerCloseObserver: (@Sendable (LocalSessionCloseNotice) async -> Void)? = nil,
        currentAuthority: @escaping @Sendable () -> Bool = { false },
        failureObserver: (@Sendable (LocalBridgeFailure) -> Void)? = nil,
        physicalCloseObserver: (@Sendable () async -> Void)? = nil,
        diagnosticObserver: (@Sendable (V2Diagnostic) -> Void)? = nil,
        trafficRegistry: ApplicationTrafficRegistry = .shared,
        allowsPhoneResume: Bool = false,
        phoneResumed: @escaping @Sendable () -> Void = {}
    ) {
        self.context = context
        self.owner = owner
        self.transport = transport
        self.serial = serial
        self.onCall = onCall
        self.onStatus = onStatus
        traffic = ApplicationTrafficSource(
            route: serial == nil ? .nativeLAN : .adbLocal, basis: .framedBridgePayload, registry: trafficRegistry)
        self.controlHandler = controlHandler
        self.permitsControl = permitsControl
        self.failureObserver = failureObserver
        self.physicalCloseObserver = physicalCloseObserver
        self.bootstrapProgress = bootstrapProgress
        self.diagnosticObserver = diagnosticObserver
        self.peerCloseObserver = peerCloseObserver
        self.currentAuthority = currentAuthority
        self.allowsPhoneResume = allowsPhoneResume
        self.phoneResumed = phoneResumed
    }
    func start() async throws {
        attachingExistingSession = context.ready
        do {
            closeHandler = context.onClose { [weak self, paths = context.paths, owner] in
                paths.down(owner)
                Task { await self?.stop(ProductError.notConnected) }
            }
            try await transport.start()
            await transport.useSessionHandshakeDeadline()
            bootstrapProgress?.awaitingC2()
            guard !closed else {
                await transport.close()
                throw ProductError.notConnected
            }
            if !attachingExistingSession {
                for frame in try context.channel.start(initiatingLocal: true) {
                    try await write(LocalBridgeFrameDecoder.encode(frame))
                }
            }
            guard !closed else { throw ProductError.notConnected }
            reader = Task { [weak self, transport] in
                do {
                    while !Task.isCancelled {
                        let bytes: Data
                        do { bytes = try await transport.read() } catch {
                            await self?.stop(error, failureStage: .transportRead)
                            return
                        }
                        try await self?.receive(bytes)
                    }
                } catch { await self?.stop(error, failureStage: .receiveOther) }
            }
            let remaining = context.channel.handshakeRemaining ?? 5
            let timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                await self?.stop(ConnectionEngineError.waiting, failureStage: .handshake)
            }
            defer { timeout.cancel() }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    guard !closed else {
                        continuation.resume(throwing: ProductError.notConnected)
                        return
                    }
                    ready = continuation
                    if attachingExistingSession {
                        connectCarrier(live: false)
                    } else if context.ready {
                        ready?.resume()
                        ready = nil
                    }
                }
            } onCancel: {
                Task { await self.stop(CancellationError()) }
            }
        } catch {
            await stop(error, failureStage: .start)
            throw error
        }
    }
    private var carrierConnected = false
    private var holdWatchSent = false
    private func connectCarrier(live: Bool) {
        guard !context.phoneHold || allowsPhoneResume else { return }
        guard !carrierConnected else { return }
        carrierConnected = true
        let kind: PathManager.Kind =
            serial == nil
            ? .lan : ((serial!.contains(":") || serial!.hasSuffix("._adb-tls-connect._tcp")) ? .wirelessADB : .usb)
        context.paths.connectValidated(
            .init(id: owner, kind: kind, serial: serial), live: live,
            send: { [weak self] bytes, kind, valid in
                guard let self else { throw ProductError.notConnected }
                try await self.writePayload(bytes, kind: kind, live: { valid() })
            },
            heartbeat: { [weak self, context] in
                guard let self else { throw ProductError.notConnected }
                try await self.writePayload(context.heartbeat(), kind: .ping)
            },
            lost: { [weak self, context, owner] in
                context.physicalRouteClosed(owner)
                Task { await self?.stop() }
            })
        context.paths.tick()
    }
    func bulkConnection(_ id: String) throws -> BulkTransferConnection? {
        guard context.ready else { throw BulkTransferError.paused }
        guard context.channel.negotiatedCapabilities.contains("bulkV2") else { return nil }
        return try context.bulkConnection(id)
    }
    func permissionRequestTransport(valid: @escaping @Sendable () -> Bool = { true }) throws
        -> PermissionRequestTransport
    {
        guard !closed, context.permitsApplicationTraffic, permitsControl(), valid() else {
            throw ProductError.notConnected
        }
        guard context.channel.negotiatedCapabilities.contains(PermissionRequestContract.capability) else {
            throw V2Error.capabilityRequired
        }
        let context = self.context
        let lifetime = self.lifetime
        let permits = self.permitsControl
        let owner = PermissionRequestOwner(
            pairingID: context.credentials.pairingID,
            session: try MacControlV2Adapter.sessionUUID(context.channel.authenticatedSessionID ?? ""),
            route: self.owner.uuidString, deviceID: context.credentials.device.deviceID ?? "")
        let live: @Sendable () -> Bool = {
            valid() && lifetime.isOpen && context.permitsApplicationTraffic && permits()
        }
        return PermissionRequestTransport(
            owner: owner, isLive: { live() },
            exchange: { [weak self] input in
                guard let self, live() else { throw ProductError.changedDevice }
                let bytes = try await self.request(
                    ProductRequest(
                        action: PermissionRequestContract.action,
                        parameters: input.productParameters(targetDeviceID: owner.deviceID), target: owner.deviceID),
                    timeout: 5, routeValid: live)
                guard live() else { throw ProductError.changedDevice }
                return try JSONDecoder().decode(ProductReply.self, from: bytes).decode(PermissionRequestSnapshot.self)
            })
    }
    func gatewayConnection() throws -> GatewayConnection {
        try context.gatewayConnection()
    }
    private func sendBulk(_ bytes: Data, kind: V2RecordKind) async throws {
        try await context.paths.send(bytes, kind: kind)
    }
    private func write(_ frame: Data) async throws {
        guard !closed else { throw ProductError.notConnected }
        try await writeMeasured(frame)
        guard !closed else { throw ProductError.notConnected }
    }
    private func writeMeasured(_ frame: Data) async throws {
        try await writer.write(.frame(frame.dropFirst(4))) { [transport, traffic] in
            try await transport.write(frame)
            traffic.sent(frame.count)
        }
    }
    private func writePayload(
        _ payload: Data, kind: V2RecordKind,
        live: @escaping @Sendable () async -> Bool = { true }
    ) async throws {
        try await writer.write(RelayTrafficLane(kind)) { [context, transport, traffic] in
            guard await live() else { throw CancellationError() }
            let frame = try LocalBridgeFrameDecoder.encode(context.channel.seal(payload, kind: kind))
            context.countSent(payload, kind: kind)
            try await transport.write(frame)
            traffic.sent(frame.count)
        }
    }
    func clipboardLease(entryGeneration: UUID, current: @escaping @Sendable () -> Bool) throws
        -> LocalClipboardSessionLease
    {
        guard !closed, context.permitsApplicationTraffic, let deviceID = context.credentials.device.deviceID else {
            throw ProductError.notConnected
        }
        let lifetime = lifetime
        let context = context
        return LocalClipboardSessionLease(
            identity: .init(
                entryGeneration: entryGeneration, physicalOwner: owner,
                deviceID: deviceID, pairingID: context.credentials.pairingID),
            isCurrent: { lifetime.isOpen && context.permitsApplicationTraffic && current() },
            request: { [self] request, timeout, valid in
                try await self.request(request, timeout: timeout, routeValid: valid)
            })
    }
    func request(
        _ request: ProductRequest, timeout: TimeInterval, budget suppliedBudget: RequestTimeBudget? = nil,
        routeValid: @escaping @Sendable () -> Bool = { true }
    ) async throws -> Data {
        guard routeValid() else { throw ProductError.changedDevice }
        let budget = suppliedBudget?.remaining(at: V2MonotonicClock.now()) ?? timeout
        return try await JSONEncoder().encode(context.request(request, timeout: budget))
    }
    private func receive(_ bytes: Data) async throws {
        traffic.received(bytes.count)
        let receivedAt = V2MonotonicClock.now()
        var stage = LocalBridgeFailure.Stage.framing
        do {
            for frame in try decoder.append(bytes) {
                stage = .channel
                if context.ready, frame.starts(with: Data("ARH2".utf8)),
                    (try? V2JSON.decode(V2Hello.self, from: V2HandshakeFrame.payload(frame))) != nil
                {
                    let kind: PathManager.Kind =
                        serial.map { $0.contains(":") || $0.hasSuffix("._adb-tls-connect._tcp") ? .wirelessADB : .usb }
                        ?? .lan
                    context.paths.requireHandshake(on: kind)
                    throw V2Error.handshakeRequired
                }
                let admittedClose = !closed && lifetime.isOpen && permitsControl() && context.hasPhysicalRoute(owner)
                if context.channel.discardsPreviousRecord(frame) { continue }
                let received = try context.channel.receive(frame)
                if received.discarded { continue }
                if received.record?.kind == .close {
                    try await lanes.enqueue(.inputControl) { [weak self] in
                        await self?.receiveClose(admitted: admittedClose)
                    }
                    return
                }
                if !received.outbound.isEmpty {
                    if context.ready {
                        try await lanes.enqueue(.inputControl) { [weak self] in
                            do { try await self?.flushBootstrap(received.outbound) } catch {
                                await self?.stop(error, failureStage: .bootstrapWrite)
                            }
                        }
                    } else {
                        stage = .bootstrapWrite
                        try await flushBootstrap(received.outbound)
                    }
                } else {
                    try finishBootstrap()
                }
                if let record = received.record {
                    context.countReceived(record)
                    if context.phoneHold && !allowsPhoneResume {
                        if record.kind == .peerSignal,
                            (try? JSONDecoder().decode([String: String].self, from: record.plaintext)) == [
                                "type": "phoneResumed"
                            ]
                        {
                            phoneResumed()
                            await stop()
                        }
                        continue
                    }
                    lastPhysicalAuthenticatedAt = receivedAt
                    context.receivedTraffic(route: owner)
                    if carrierConnected {
                        ready?.resume()
                        ready = nil
                    }
                    try await lanes.enqueue(RelayTrafficLane(record.kind), bytes: record.plaintext.count) { [self] in
                        await handleRecord(record, receivedAt: receivedAt)
                    }
                }
            }
        } catch {
            await stop(error, failureStage: stage)
            throw error
        }
    }
    private func finishBootstrap() throws {
        try context.didFlushBootstrap()
        if context.ready {
            if context.phoneHold && !allowsPhoneResume {
                if !holdWatchSent {
                    holdWatchSent = true
                    Task { [weak self] in
                        do {
                            try await self?.writePayload(Data(#"{"type":"observePhoneHold"}"#.utf8), kind: .peerSignal)
                        } catch { await self?.stop(error) }
                    }
                }
            } else if !carrierConnected {
                connectCarrier(live: context.owner == owner)
            }
            ready?.resume()
            ready = nil
        }
    }
    private func flushBootstrap(_ frames: [Data]) async throws {
        for frame in frames { try await writeMeasured(LocalBridgeFrameDecoder.encode(frame)) }
        try finishBootstrap()
    }
    private func receiveClose(admitted: Bool) async {
        if admitted {
            await peerCloseObserver?(
                LocalSessionCloseNotice(
                    context: context, owner: owner,
                    isCurrent: { [currentAuthority, context, owner, lifetime] in
                        lifetime.isOpen && context.hasPhysicalRoute(owner) && currentAuthority()
                    }))
        }
        context.close()
        await stop()
    }
    private func handleRecord(_ record: V2OpenedRecord, receivedAt: TimeInterval) async {
        await dispatchRecord(record, receivedAt: receivedAt)
        if record.kind == .rekey || context.channel.needsRekey {
            await stop(V2Error.rekeyRequired, failureStage: .channel)
        }
    }
    private func dispatchRecord(_ record: V2OpenedRecord, receivedAt: TimeInterval) async {
        guard context.ready else { return }
        var stage = LocalBridgeFailure.Stage.receiveOther
        do {
            stage = .bulkReceive
            if try context.bulk.receive(record, route: owner.uuidString) { return }
            stage = .gatewayReceive
            if record.kind == .screenControl || record.kind == .screenData,
                let sessionID = context.channel.authenticatedSessionID,
                try await ReverseScreenHost.receive(
                    record, peerID: context.credentials.pairingID, sessionID: sessionID,
                    route: context.owner.uuidString, capabilities: Set(context.channel.negotiatedCapabilities),
                    live: { [weak context] in context?.ready == true },
                    send: { [context] bytes, kind in
                        try await context.paths.send(bytes, kind: kind)
                    })
            {
                return
            }
            if try context.gateway.receive(record, route: owner.uuidString) {
                context.receivedMediaTraffic(record, route: owner)
                return
            }
            stage = .receiveOther
            if let diagnostic = record.message as? V2Diagnostic,
                !closed, lifetime.isOpen, context.permitsApplicationTraffic,
                context.channel.negotiatedCapabilities.contains("typedDiagnostics")
            {
                diagnosticObserver?(diagnostic)
            }
            if let pong = record.message as? V2Pong { context.acceptPong(pong) }
            if let event = record.message as? V2Event, event.observation.domain == .calls, let serial,
                context.permitsApplicationTraffic
            {
                await onCall(
                    LocalCallObservation(
                        serial: serial, context: context, physicalIsCurrent: { [lifetime] in lifetime.isOpen },
                        currentAuthority: currentAuthority, event: event, receivedAt: receivedAt))
                guard !closed else { return }
            }
            if record.kind == .macControlRequest {
                stage = .controlReceive
                try await receiveControl(record)
                guard !closed else { return }
                return
            }
            if let snapshot = record.message as? V2Snapshot, let onStatus, context.permitsApplicationTraffic,
                let (status, evidence) = try context.deviceStatus(snapshot, receivedAt: receivedAt)
            {
                await onStatus(status, evidence)
                return
            }
            if let nativeReceiver, context.permitsApplicationTraffic,
                record.kind == .macControlRequest || record.kind == .event || record.kind == .diagnostic
            {
                stage = .nativeReceive
                try await nativeReceiver(record, receivedAt)
                guard !closed else { return }
            }
            stage = .receiveOther
            if let failure = record.message as? V2Failure,
                context.receiveFailure(failure, receivedAt: receivedAt)
            {
                return
            }
            if let reply = record.message as? V2ProductReply {
                if context.receiveReply(reply, receivedAt: receivedAt) { return }
            }
        } catch { failureObserver?(LocalBridgeFailure(stage: stage, error: error)) }
    }
    private func receiveControl(_ record: V2OpenedRecord) async throws {
        guard !closed, context.permitsApplicationTraffic, permitsControl() else { return }
        let envelope = try MacControlV2Adapter.envelope(record.plaintext, kind: record.kind)
        let value = try envelope.decodedPayload(as: RelayMacControlRequestPayload.self)
        controls.beginSession(try MacControlV2Adapter.sessionUUID(context.channel.authenticatedSessionID ?? ""))
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        let handler = await controlHandler()
        guard !closed, context.permitsApplicationTraffic, permitsControl() else { return }
        let reply: MacControlReply
        do {
            let request = try value.normalized(
                nowEpochMilliseconds: now,
                sentAtEpochMilliseconds: envelope.sentAtEpochMilliseconds, requestID: envelope.id)
            let capabilities = Set(context.channel.negotiatedCapabilities)
            try MacControlV2Adapter.validateCapabilities(request, capabilities: capabilities)
            if request.action == .lock,
                let earlier = await handler?.lockReply(
                    requestID: envelope.id,
                    pairedPrincipal: context.credentials.pairingID)
            {
                reply = earlier
            } else if let handler, controls.accept(request) {
                let context = self.context
                let permits = self.permitsControl
                if request.findSound?.operation == .watch {
                    context.watchMacFind(handler: handler, requestID: envelope.id, authorized: permits)
                    return
                }
                let handle: @Sendable () async -> MacControlReply = {
                    await handler.handle(
                        request, nowEpochMilliseconds: now, pairedPrincipal: context.credentials.pairingID,
                        deviceID: context.credentials.device.deviceID, capabilities: capabilities,
                        route: context.owner.uuidString, sessionLive: { context.permitsApplicationTraffic },
                        authorized: { context.permitsApplicationTraffic && permits() })
                }
                if MacControlV2Adapter.canReplyIndependently(request) {
                    let requestID = envelope.id
                    Task { [weak self] in await self?.answerControl(await handle(), to: requestID) }
                    return
                }
                reply = await handle()
            } else {
                reply = .failure(handler == nil ? .unsupported : .stale)
            }
        } catch let code as MacControlErrorCode { reply = .failure(code) } catch { reply = .failure(.invalidRequest) }
        defer { if value.request.action == .phoneOff && reply.ok { context.close() } }
        try await sendControlReply(reply, to: envelope.id)
    }
    private func sendControlReply(_ reply: MacControlReply, to requestID: String) async throws {
        guard context.permitsApplicationTraffic, permitsControl() else { return }
        let response = try RelayEnvelope(
            replyTo: requestID, kind: .macControlReply,
            payload: RelayMacControlReplyPayload(
                reply: MacControlV2Adapter.project(reply, capabilities: Set(context.channel.negotiatedCapabilities))))
        try await sendNativeControlReply(response)
    }
    private func answerControl(_ reply: MacControlReply, to requestID: String) async {
        guard !closed else { return }
        do { try await sendControlReply(reply, to: requestID) } catch {
            failureObserver?(LocalBridgeFailure(stage: .controlReceive, error: error))
        }
    }
    func stop(_ error: Error = ProductError.notConnected, failureStage: LocalBridgeFailure.Stage? = nil) async {
        if closed {
            if !stopFinished { await withCheckedContinuation { stopWaiters.append($0) } }
            return
        }
        closed = true
        if attachingExistingSession, lastPhysicalAuthenticatedAt == nil, !(error is CancellationError) {
            let kind: PathManager.Kind =
                serial.map { $0.contains(":") || $0.hasSuffix("._adb-tls-connect._tcp") ? .wirelessADB : .usb } ?? .lan
            context.paths.requireHandshake(on: kind)
        }
        traffic.retire()
        defer {
            stopFinished = true
            let waiters = stopWaiters
            stopWaiters.removeAll()
            waiters.forEach { $0.resume() }
        }
        if let failureStage, !(error is CancellationError) {
            failureObserver?(LocalBridgeFailure(stage: failureStage, error: error))
        }
        lifetime.close()
        if let closeHandler {
            context.removeCloseHandler(closeHandler)
            self.closeHandler = nil
        }
        let releasesOnContextClose = context.ready
        if releasesOnContextClose {
            let handler = controlHandler
            let route = context.owner.uuidString
            context.onClose {
                Task {
                    guard let handler = await handler() else { return }
                    await handler.releaseTrackpad(route: route)
                    await handler.releaseNotifications(route: route)
                }
            }
        }
        context.physicalRouteClosed(owner)
        if context.phoneHold && !allowsPhoneResume { context.close() }
        reader?.cancel()
        reader = nil
        await writer.close(error)
        ready?.resume(throwing: error)
        ready = nil
        await physicalCloseObserver?()
        await transport.close()
        if !releasesOnContextClose, let handler = await controlHandler() {
            await handler.releaseTrackpad(route: context.owner.uuidString)
            await handler.releaseNotifications(route: context.owner.uuidString)
        }
    }
}

public enum RelayProductAdapter {
    public static func reply(_ reply: V2ProductReply) throws -> ProductReply {
        ProductReply(
            refusalReason: reply.refusalReason, ok: reply.ok, error: reply.code?.rawValue,
            data: try reply.result.map { try JSONEncoder().encode($0) })
    }
}
