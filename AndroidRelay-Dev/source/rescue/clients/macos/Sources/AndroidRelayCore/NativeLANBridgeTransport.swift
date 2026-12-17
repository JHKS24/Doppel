import Darwin
import Foundation
import Network

public enum NativeLANBridgeError: Error, Sendable, Equatable {
    case addressScope, localNetworkDenied, closed, busy, connectDeadline, handshakeDeadline, readDeadline,
        writeDeadline, truncatedFrame
}

public enum NativeLANFailureDiagnostic {
    public static func isLocalNetworkDenied(status: NWPath.Status, reason: NWPath.UnsatisfiedReason) -> Bool {
        status == .unsatisfied && reason == .localNetworkDenied
    }
    public static func fields(for error: Error) -> [String: String] {
        if let error = error as? NativeLANBridgeError {
            let code: String
            switch error {
            case .addressScope: code = "addressScope"
            case .localNetworkDenied: code = "localNetworkDenied"
            case .closed: code = "closed"
            case .busy: code = "busy"
            case .connectDeadline: code = "connectDeadline"
            case .handshakeDeadline: code = "handshakeDeadline"
            case .readDeadline: code = "readDeadline"
            case .writeDeadline: code = "writeDeadline"
            case .truncatedFrame: code = "truncatedFrame"
            }
            return ["errorType": "NativeLANBridgeError", "errorCode": code]
        }
        if let error = error as? NWError {
            switch error {
            case .posix(let code):
                return ["errorType": "NWError", "errorDomain": "posix", "errorCode": String(code.rawValue)]
            case .dns(let code): return ["errorType": "NWError", "errorDomain": "dns", "errorCode": String(code)]
            case .tls(let code): return ["errorType": "NWError", "errorDomain": "tls", "errorCode": String(code)]
            @unknown default: return ["errorType": "NWError", "errorDomain": "unknown"]
            }
        }
        if error is CancellationError { return ["errorType": "CancellationError"] }
        return ["errorType": "other"]
    }
}

internal struct NativeLANWaitingDiagnostic {
    private var reported = false
    mutating func take(_ error: NWError, opening: Bool, closed: Bool) -> [String: String]? {
        guard opening, !closed, !reported else { return nil }
        reported = true
        return NativeLANFailureDiagnostic.fields(for: error)
    }
    mutating func deliver(
        _ error: NWError, opening: Bool, closed: Bool,
        to observer: (([String: String]) -> Void)?
    ) {
        guard let fields = take(error, opening: opening, closed: closed) else { return }
        observer?(fields)
    }
}

public struct NativeLANBridgeAddress: Sendable, Equatable {
    public let address: String
    public let port: UInt16
    public let interfaceName: String
    var candidateKey: String {
        let literal = String(address.split(separator: "%")[0])
        var value = in6_addr()
        let host: String
        if inet_pton(AF_INET6, literal, &value) == 1 {
            host = withUnsafeBytes(of: value) { $0.map { String(format: "%02x", $0) }.joined() }
        } else {
            host = literal
        }
        return host + "/" + String(port) + "/" + interfaceName
    }
    public init(address: String, port: UInt16, interfaceName: String) throws {
        try self.init(
            address: address, port: port, interfaceName: interfaceName,
            interfaceExists: { if_nametoindex($0) != 0 })
        guard Self.onLink(address: address, interfaceName: interfaceName) else {
            throw NativeLANBridgeError.addressScope
        }
    }
    private static func onLink(address: String, interfaceName: String) -> Bool {
        let literal = String(address.split(separator: "%")[0])
        var target4 = in_addr()
        var target6 = in6_addr()
        let family: Int32
        let target: [UInt8]
        if inet_pton(AF_INET, literal, &target4) == 1 {
            family = AF_INET
            target = withUnsafeBytes(of: target4) { Array($0) }
        } else {
            guard inet_pton(AF_INET6, literal, &target6) == 1 else { return false }
            family = AF_INET6
            target = withUnsafeBytes(of: target6) { Array($0) }
        }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return false }
        defer { freeifaddrs(list) }
        var cursor = list
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard String(cString: entry.pointee.ifa_name) == interfaceName,
                entry.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                entry.pointee.ifa_flags & UInt32(IFF_POINTOPOINT | IFF_LOOPBACK) == 0,
                !["utun", "tun", "ppp", "ipsec", "awdl", "llw"].contains(where: interfaceName.hasPrefix),
                let own = entry.pointee.ifa_addr, let mask = entry.pointee.ifa_netmask,
                Int32(own.pointee.sa_family) == family
            else { continue }
            let local: [UInt8]
            let bits: [UInt8]
            if family == AF_INET {
                var value = own.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                var netmask = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                local = withUnsafeBytes(of: &value) { Array($0) }
                bits = withUnsafeBytes(of: &netmask) { Array($0) }
            } else {
                var value = own.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                var netmask = mask.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                local = withUnsafeBytes(of: &value) { Array($0) }
                bits = withUnsafeBytes(of: &netmask) { Array($0) }
            }
            if zip(zip(target, local), bits).allSatisfy({ ($0.0.0 & $0.1) == ($0.0.1 & $0.1) }),
                bits.contains(where: { $0 != 0 })
            {
                return true
            }
        }
        return false
    }
    internal init(address: String, port: UInt16, interfaceName: String, interfaceExists: (String) -> Bool) throws {
        guard port != 0, !interfaceName.isEmpty, interfaceName.utf8.count <= 32,
            interfaceExists(interfaceName)
        else { throw NativeLANBridgeError.addressScope }
        let pieces = address.split(separator: "%", omittingEmptySubsequences: false)
        guard pieces.count <= 2, !pieces.isEmpty else { throw NativeLANBridgeError.addressScope }
        let literal = String(pieces[0])
        var v4 = in_addr()
        var v6 = in6_addr()
        if inet_pton(AF_INET, literal, &v4) == 1 {
            let bytes = withUnsafeBytes(of: v4) { Array($0) }
            guard pieces.count == 1, (1..<224).contains(bytes[0]), bytes[0] != 127 else {
                throw NativeLANBridgeError.addressScope
            }
        } else if inet_pton(AF_INET6, literal, &v6) == 1 {
            let bytes = withUnsafeBytes(of: v6) { Array($0) }
            let linkLocal = bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80
            guard bytes[0] & 0xe0 == 0x20 || bytes[0] & 0xfe == 0xfc || linkLocal,
                pieces.count == 1 || String(pieces[1]) == interfaceName,
                !linkLocal || pieces.count == 2
            else { throw NativeLANBridgeError.addressScope }
        } else {
            throw NativeLANBridgeError.addressScope
        }
        self.address = address
        self.port = port
        self.interfaceName = interfaceName
    }
}

internal protocol NativeLANByteConnection: Sendable {
    func start() async throws
    func receive() async throws -> Data?
    func send(_ bytes: Data) async throws
    func cancel() async
}

enum NativeLANConnectionParameters {
    static func make() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        return NWParameters(tls: nil, tcp: tcp)
    }
}

private actor NativeLANNWConnection: NativeLANByteConnection {
    let connection: NWConnection
    let queue = DispatchQueue(label: "local.androidrelay.native-lan")
    var opening: CheckedContinuation<Void, Error>?
    var receiving: CheckedContinuation<Data?, Error>?
    var sends: [UUID: CheckedContinuation<Void, Error>] = [:]
    var closed = false
    var eof = false
    var waitingDiagnostic = NativeLANWaitingDiagnostic()
    let onWaiting: (@Sendable ([String: String]) -> Void)?
    init(
        address: NativeLANBridgeAddress, interface: NWInterface,
        onWaiting: (@Sendable ([String: String]) -> Void)? = nil
    ) throws {
        self.onWaiting = onWaiting
        guard interface.name == address.interfaceName else { throw NativeLANBridgeError.addressScope }
        let parameters = NativeLANConnectionParameters.make()
        parameters.requiredInterface = interface
        parameters.prohibitExpensivePaths = false
        parameters.allowLocalEndpointReuse = false
        connection = NWConnection(
            host: NWEndpoint.Host(address.address), port: .init(rawValue: address.port)!, using: parameters)
    }
    func start() async throws {
        guard !closed, opening == nil else { throw NativeLANBridgeError.closed }
        try await withCheckedThrowingContinuation { continuation in
            opening = continuation
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready: Task { await self?.opened(nil) }
                case .waiting(let error):
                    let path = self?.connection.currentPath
                    let denied =
                        path.map {
                            NativeLANFailureDiagnostic.isLocalNetworkDenied(
                                status: $0.status, reason: $0.unsatisfiedReason)
                        } ?? false
                    Task { await self?.waiting(error, localNetworkDenied: denied) }
                case .failed(let error): Task { await self?.opened(error) }
                case .cancelled: Task { await self?.opened(NativeLANBridgeError.closed) }
                default: break
                }
            }
            connection.pathUpdateHandler = { [weak self] path in
                let denied = NativeLANFailureDiagnostic.isLocalNetworkDenied(
                    status: path.status, reason: path.unsatisfiedReason)
                if denied { Task { await self?.deniedLocalNetwork() } }
            }
            connection.start(queue: queue)
        }
    }
    private func deniedLocalNetwork() {
        guard !closed, opening != nil else { return }
        opened(NativeLANBridgeError.localNetworkDenied)
    }
    private func waiting(_ error: NWError, localNetworkDenied: Bool) {
        if localNetworkDenied {
            deniedLocalNetwork()
            return
        }
        waitingDiagnostic.deliver(error, opening: opening != nil, closed: closed, to: onWaiting)
    }
    private func opened(_ error: Error?) {
        guard let waiter = opening else { return }
        opening = nil
        if closed {
            waiter.resume(throwing: NativeLANBridgeError.closed)
        } else if let error {
            waiter.resume(throwing: error)
        } else {
            waiter.resume()
        }
    }
    func receive() async throws -> Data? {
        guard !closed else { throw NativeLANBridgeError.closed }
        guard !eof else { return nil }
        guard receiving == nil else { throw NativeLANBridgeError.busy }
        return try await withCheckedThrowingContinuation { continuation in
            receiving = continuation
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
                [weak self] bytes, _, complete, error in
                Task { await self?.received(bytes, complete: complete, error: error) }
            }
        }
    }
    private func received(_ bytes: Data?, complete: Bool, error: Error?) {
        guard let waiter = receiving else { return }
        receiving = nil
        if closed {
            waiter.resume(throwing: NativeLANBridgeError.closed)
        } else if let error {
            waiter.resume(throwing: error)
        } else {
            eof = complete
            waiter.resume(returning: bytes?.isEmpty == false ? bytes : nil)
        }
    }
    func send(_ bytes: Data) async throws {
        guard !closed else { throw NativeLANBridgeError.closed }
        let id = UUID()
        try await withCheckedThrowingContinuation { continuation in
            sends[id] = continuation
            connection.send(
                content: bytes,
                completion: .contentProcessed { [weak self] error in
                    Task { await self?.sent(id, error: error) }
                })
        }
    }
    private func sent(_ id: UUID, error: Error?) {
        guard let waiter = sends.removeValue(forKey: id) else { return }
        if let error { waiter.resume(throwing: error) } else { waiter.resume() }
    }
    func cancel() {
        guard !closed else { return }
        closed = true
        connection.stateUpdateHandler = nil
        connection.pathUpdateHandler = nil
        connection.cancel()
        opening?.resume(throwing: NativeLANBridgeError.closed)
        opening = nil
        receiving?.resume(throwing: NativeLANBridgeError.closed)
        receiving = nil
        let pending = sends.values
        sends = [:]
        pending.forEach { $0.resume(throwing: NativeLANBridgeError.closed) }
    }
}

public actor NativeLANBridgeTransport: LocalBridgeTransport {
    public struct Limits: Sendable {
        public var connectSeconds: Double = 5
        public var handshakeSeconds: Double = V2SecureSession.handshakeTimeout
        public var readSeconds: Double = 15
        public var writeSeconds: Double = 10
        public var queuedBytes = 2 * (LocalBridgeFrameDecoder.maximumFrameBytes + 4)
        public var queuedFrames = 128
        public init() {}
    }
    private let connection: any NativeLANByteConnection
    private let limits: Limits
    private var handshakeFinished = false
    private var partialTimer: Task<Void, Never>?
    private var started = false
    private var opening = false
    private var failure: Error?
    private var cleanupFinished = false
    private var cleanupWaiters: [CheckedContinuation<Void, Never>] = []
    private var decoder = LocalBridgeFrameDecoder()
    private var buffered = 0
    private var drainingEOF = false
    private var frames = RelayFIFO<Data>()
    private var frameBytes = 0
    private var spaceWaiter: CheckedContinuation<Void, Error>?
    internal var queuedFrameCount: Int { frames.count }
    private let writer = RelayPriorityWriter()
    private var reader: Task<Void, Never>?
    private var connectTimer: Task<Void, Never>?
    private var handshakeTimer: Task<Void, Never>?
    private var readTimer: Task<Void, Never>?
    private var readWaiter: CheckedContinuation<Data, Error>?
    public init(
        address: NativeLANBridgeAddress, interface: NWInterface, limits: Limits = Limits(),
        onWaiting: (@Sendable ([String: String]) -> Void)? = nil
    ) throws {
        try Self.validate(limits)
        self.connection = try NativeLANNWConnection(address: address, interface: interface, onWaiting: onWaiting)
        self.limits = limits
    }
    internal init(connection: any NativeLANByteConnection, limits: Limits = Limits()) throws {
        try Self.validate(limits)
        self.connection = connection
        self.limits = limits
    }
    private static func validate(_ limits: Limits) throws {
        guard
            [limits.connectSeconds, limits.handshakeSeconds, limits.readSeconds, limits.writeSeconds].allSatisfy({
                $0.isFinite && $0 > 0 && $0 <= 120
            }),
            (12...2 * (LocalBridgeFrameDecoder.maximumFrameBytes + 4)).contains(limits.queuedBytes),
            (1...128).contains(limits.queuedFrames)
        else { throw V2Error.size }
    }
    private func timer(_ seconds: Double, _ error: NativeLANBridgeError) -> Task<Void, Never> {
        Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.stop(error)
        }
    }
    public func start() async throws {
        try Task.checkCancellation()
        if let failure { throw failure }
        if started { return }
        guard !opening else { throw NativeLANBridgeError.busy }
        opening = true
        connectTimer = timer(limits.connectSeconds, .connectDeadline)
        do {
            try await withTaskCancellationHandler {
                try await connection.start()
            } onCancel: {
                Task { await self.stop(CancellationError()) }
            }
            if let failure { throw failure }
            try Task.checkCancellation()
            connectTimer?.cancel()
            connectTimer = nil
            opening = false
            started = true
            handshakeTimer = timer(limits.handshakeSeconds, .handshakeDeadline)
            reader = Task { [weak self, connection] in
                do {
                    while !Task.isCancelled {
                        guard let bytes = try await connection.receive() else {
                            await self?.ended()
                            return
                        }
                        try await self?.received(bytes)
                    }
                } catch { await self?.stop(error) }
            }
        } catch {
            await stop(error)
            throw failure ?? error
        }
    }
    public func useSessionHandshakeDeadline() {
    }
    public func finishCandidateHandshakeDeadline() throws {
        if let failure { throw failure }
        guard started else { throw NativeLANBridgeError.closed }
        handshakeTimer?.cancel()
        handshakeTimer = nil
        handshakeFinished = true
        readTimer?.cancel()
        readTimer = nil
    }
    private func received(_ bytes: Data) async throws {
        if let failure { throw failure }
        guard !bytes.isEmpty else { throw NativeLANBridgeError.closed }
        if buffered == 0 { partialTimer = timer(limits.readSeconds, .readDeadline) }
        buffered += bytes.count
        let decoded = try decoder.append(bytes)
        let encodedFrames = try decoded.map(LocalBridgeFrameDecoder.encode)
        buffered -= encodedFrames.reduce(0) { $0 + $1.count }
        if buffered == 0 {
            partialTimer?.cancel()
            partialTimer = nil
        } else if !decoded.isEmpty {
            partialTimer?.cancel()
            partialTimer = timer(limits.readSeconds, .readDeadline)
        }
        for encoded in encodedFrames {
            guard encoded.count <= limits.queuedBytes else { throw V2Error.size }
            while readWaiter == nil
                && (frames.count >= limits.queuedFrames || frameBytes > limits.queuedBytes - encoded.count)
            {
                partialTimer?.cancel()
                partialTimer = nil
                try await withCheckedThrowingContinuation { spaceWaiter = $0 }
                if let failure { throw failure }
            }
            if let waiter = readWaiter {
                readWaiter = nil
                readTimer?.cancel()
                readTimer = nil
                waiter.resume(returning: encoded)
            } else {
                guard frames.count < limits.queuedFrames,
                    encoded.count <= limits.queuedBytes - frameBytes
                else { throw V2Error.size }
                frames.append(encoded)
                frameBytes += encoded.count
            }
        }
        guard buffered <= limits.queuedBytes else { throw V2Error.size }
        while buffered > limits.queuedBytes - frameBytes {
            partialTimer?.cancel()
            partialTimer = nil
            try await withCheckedThrowingContinuation { spaceWaiter = $0 }
            if let failure { throw failure }
        }
        if buffered > 0, partialTimer == nil { partialTimer = timer(limits.readSeconds, .readDeadline) }
    }
    private func consumedFrame() -> Data {
        let frame = frames.removeFirst()
        frameBytes -= frame.count
        let waiter = spaceWaiter
        spaceWaiter = nil
        waiter?.resume()
        return frame
    }

    private func ended() async {
        drainingEOF = buffered == 0
        await stop(buffered == 0 ? NativeLANBridgeError.closed : NativeLANBridgeError.truncatedFrame)
    }
    internal var waitingForFrame: Bool { readWaiter != nil }
    public func read() async throws -> Data {
        try Task.checkCancellation()
        if drainingEOF, !frames.isEmpty { return consumedFrame() }
        if let failure { throw failure }
        guard started else { throw NativeLANBridgeError.closed }
        guard readWaiter == nil else { throw NativeLANBridgeError.busy }
        if !frames.isEmpty { return consumedFrame() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                readWaiter = continuation
                if !handshakeFinished { readTimer = timer(limits.readSeconds, .readDeadline) }
            }
        } onCancel: {
            Task { await self.stop(CancellationError()) }
        }
    }
    public func write(_ bytes: Data) async throws {
        try Task.checkCancellation()
        if let failure { throw failure }
        guard started else { throw NativeLANBridgeError.closed }
        guard bytes.count >= 12, bytes.count <= LocalBridgeFrameDecoder.maximumFrameBytes + 4,
            bytes.prefix(4).reduce(0, { ($0 << 8) | Int($1) }) == bytes.count - 4
        else { throw V2Error.size }
        try await writer.write(.frame(Data(bytes.dropFirst(4)))) {
            try await self.writeFrame(bytes)
        }
    }
    private func writeFrame(_ bytes: Data) async throws {
        if let failure { throw failure }
        let deadline = timer(limits.writeSeconds, .writeDeadline)
        defer { deadline.cancel() }
        do {
            if handshakeFinished {
                let sending = Task { [connection] in try await connection.send(bytes) }
                try await sending.value
            } else {
                try await withTaskCancellationHandler {
                    try await connection.send(bytes)
                } onCancel: {
                    Task { await self.stop(CancellationError()) }
                }
            }
            if let failure { throw failure }
        } catch {
            await stop(error)
            throw failure ?? error
        }
        try Task.checkCancellation()
    }
    private func stop(_ error: Error) async {
        if failure != nil {
            if !cleanupFinished { await withCheckedContinuation { cleanupWaiters.append($0) } }
            return
        }
        failure = error
        connectTimer?.cancel()
        handshakeTimer?.cancel()
        readTimer?.cancel()
        partialTimer?.cancel()
        reader?.cancel()
        if !drainingEOF {
            frames.removeAll()
            frameBytes = 0
        }
        buffered = 0
        let waitingRead = readWaiter
        readWaiter = nil
        let waitingSpace = spaceWaiter
        spaceWaiter = nil
        await connection.cancel()
        await writer.close(error)
        cleanupFinished = true
        waitingRead?.resume(throwing: error)
        waitingSpace?.resume(throwing: error)
        let waiters = cleanupWaiters
        cleanupWaiters = []
        waiters.forEach { $0.resume() }
    }
    public func close() async {
        drainingEOF = false
        frames.removeAll()
        frameBytes = 0
        await stop(NativeLANBridgeError.closed)
    }
}
