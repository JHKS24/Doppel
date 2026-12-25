import AndroidRelayCore
import Darwin
import Foundation
import Network
import SystemConfiguration

struct MacProbeEndpoint: Sendable, Equatable {
    let host: String
    let port: UInt16
    let route: String
    let peerIdentity: String
}

struct MacProbeTCPResult: Sendable {
    let connected: Bool
    let connectMilliseconds: Int64?
    let reason: String?
}

struct MacProbeSystem: Sendable {
    var network: @Sendable () async throws -> HelperProbeSnapshot
    var adb: @Sendable (URL?) async throws -> ADBPassiveObservation
    var tcp: @Sendable (MacProbeEndpoint) async throws -> MacProbeTCPResult

    static let live = MacProbeSystem(
        network: {
            let reader = MacProbePathRead()
            let fields = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { reader.start($0) }
            } onCancel: {
                reader.cancel()
            }
            try Task.checkCancellation()
            return .init(fields: fields.merging(networkInterfacesAndRoutes()) { _, current in current })
        },
        adb: { executable in
            try await ADBServerStartupGate.passiveObservation(executableURL: executable)
        },
        tcp: { endpoint in
            guard !endpoint.host.isEmpty, endpoint.port > 0 else { throw HelperError.invalid }
            let reader = MacProbeTCPRead(endpoint: endpoint)
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { reader.start($0) }
            } onCancel: {
                reader.cancel()
            }
        })

    private static func networkInterfacesAndRoutes() -> [String: HelperProbeField] {
        var result = [String: HelperProbeField]()
        var list: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&list) == 0 {
            defer { freeifaddrs(list) }
            var names = Set<String>()
            var cursor = list
            while let entry = cursor {
                names.insert(String(cString: entry.pointee.ifa_name))
                cursor = entry.pointee.ifa_next
            }
            result["interfaces"] = .read(.array(names.sorted().map(HelperJSON.string)))
        } else {
            result["interfaces"] = .unreadable("apiUnavailable")
        }
        for family in ["IPv4", "IPv6"] {
            let prefix = family.lowercased()
            let state = SCDynamicStoreCopyValue(nil, "State:/Network/Global/\(family)" as CFString) as? [String: Any]
            let interface = state?[kSCDynamicStorePropNetPrimaryInterface as String] as? String
            let gateway =
                state?[family == "IPv4" ? kSCPropNetIPv4Router as String : kSCPropNetIPv6Router as String] as? String
            result[prefix + "DefaultInterface"] =
                interface.map { .read(.string($0)) } ?? .unreadable("routeUnavailable")
            result[prefix + "DefaultGateway"] = gateway.map { .read(.string($0)) } ?? .unreadable("routeUnavailable")
        }
        return result
    }
}

private final class MacProbePathRead: @unchecked Sendable {
    private let lock = NSLock(), monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "local.androidrelay.helper-probe.path")
    private var continuation: CheckedContinuation<[String: HelperProbeField], Error>?
    private var finished = false

    func start(_ value: CheckedContinuation<[String: HelperProbeField], Error>) {
        let started = lock.withLock { () -> Bool in
            guard !finished else { return false }
            continuation = value
            monitor.pathUpdateHandler = { [weak self] path in self?.finish(.success(Self.fields(path))) }
            monitor.start(queue: queue)
            return true
        }
        if !started { value.resume(throwing: CancellationError()) }
    }
    func cancel() { finish(.failure(CancellationError())) }
    private func finish(_ result: Result<[String: HelperProbeField], Error>) {
        let completion = lock.withLock { () -> (Bool, CheckedContinuation<[String: HelperProbeField], Error>?) in
            guard !finished else { return (false, nil) }
            finished = true
            defer { continuation = nil }
            return (true, continuation)
        }
        guard completion.0 else { return }
        monitor.cancel()
        completion.1?.resume(with: result)
    }
    private static func fields(_ path: NWPath) -> [String: HelperProbeField] {
        let status: HelperProbeField
        switch path.status {
        case .satisfied: status = .read(.string("satisfied"))
        case .unsatisfied: status = .read(.string("unsatisfied"))
        case .requiresConnection: status = .read(.string("requiresConnection"))
        @unknown default: status = .unreadable("unknownPathStatus")
        }
        let types: [(NWInterface.InterfaceType, String)] = [
            (.wifi, "wifi"), (.wiredEthernet, "wiredEthernet"), (.cellular, "cellular"), (.loopback, "loopback"),
            (.other, "other"),
        ]
        return [
            "pathStatus": status,
            "interfaceTypes": .read(.array(types.filter { path.usesInterfaceType($0.0) }.map { .string($0.1) })),
            "expensive": .read(.bool(path.isExpensive)), "constrained": .read(.bool(path.isConstrained)),
            "supportsIPv4": .read(.bool(path.supportsIPv4)), "supportsIPv6": .read(.bool(path.supportsIPv6)),
            "supportsDNS": .read(.bool(path.supportsDNS)),
        ]
    }
}

private final class MacProbeTCPRead: @unchecked Sendable {
    private let lock = NSLock(), connection: NWConnection
    private let queue = DispatchQueue(label: "local.androidrelay.helper-probe.tcp")
    private var continuation: CheckedContinuation<MacProbeTCPResult, Error>?
    private var timer: DispatchWorkItem?
    private var finished = false
    private var startedAt = DispatchTime.now().uptimeNanoseconds
    init(endpoint: MacProbeEndpoint) {
        connection = NWConnection(
            host: NWEndpoint.Host(endpoint.host), port: NWEndpoint.Port(rawValue: endpoint.port)!, using: .tcp)
    }
    func start(_ value: CheckedContinuation<MacProbeTCPResult, Error>) {
        let started = lock.withLock { () -> Bool in
            guard !finished else { return false }
            continuation = value
            startedAt = DispatchTime.now().uptimeNanoseconds
            connection.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    let elapsed = Int64((DispatchTime.now().uptimeNanoseconds - self.startedAt) / 1_000_000)
                    self.finish(.success(.init(connected: true, connectMilliseconds: elapsed, reason: nil)))
                case .failed:
                    self.finish(.success(.init(connected: false, connectMilliseconds: nil, reason: "connectionFailed")))
                case .cancelled: self.finish(.failure(CancellationError()))
                default: break
                }
            }
            let timeout = DispatchWorkItem { [weak self] in
                self?.finish(.success(.init(connected: false, connectMilliseconds: nil, reason: "deadline")))
            }
            timer = timeout
            queue.asyncAfter(deadline: .now() + 10, execute: timeout)
            connection.start(queue: queue)
            return true
        }
        if !started { value.resume(throwing: CancellationError()) }
    }
    func cancel() { finish(.failure(CancellationError())) }
    private func finish(_ result: Result<MacProbeTCPResult, Error>) {
        let completion = lock.withLock { () -> (Bool, CheckedContinuation<MacProbeTCPResult, Error>?) in
            guard !finished else { return (false, nil) }
            finished = true
            timer?.cancel()
            timer = nil
            defer { continuation = nil }
            return (true, continuation)
        }
        guard completion.0 else { return }
        connection.cancel()
        completion.1?.resume(with: result)
    }
}
