import Darwin
import Foundation
import Network
import SystemConfiguration

public struct NativeLANDiscoveredService: Sendable, Equatable {
    public let instance: String
    public let address: NativeLANBridgeAddress
    public init(instance: String, address: NativeLANBridgeAddress) {
        self.instance = instance
        self.address = address
    }
    public var key: String { address.candidateKey }
}
public protocol NativeLANServiceDiscovering: Sendable { func services() async -> [NativeLANDiscoveredService] }
public struct SystemNativeLANServiceDiscovery: NativeLANServiceDiscovering {
    private let collectionSeconds: TimeInterval
    public init(collectionSeconds: TimeInterval = 2) { self.collectionSeconds = min(2, max(0.1, collectionSeconds)) }
    public static func gateway(port: UInt16) -> NativeLANDiscoveredService? {
        guard let state = SCDynamicStoreCopyValue(nil, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
            let host = state[kSCPropNetIPv4Router as String] as? String,
            let interface = state[kSCDynamicStorePropNetPrimaryInterface as String] as? String,
            let address = try? NativeLANBridgeAddress(address: host, port: port, interfaceName: interface)
        else { return nil }
        return NativeLANDiscoveredService(instance: "gateway", address: address)
    }
    public static func reportedEndpoints(_ values: [String]) -> [NativeLANDiscoveredService] {
        guard values.count <= 16 else { return [] }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var names = Set<String>()
        var cursor = list
        while let item = cursor {
            names.insert(String(cString: item.pointee.ifa_name))
            cursor = item.pointee.ifa_next
        }
        var result: [NativeLANDiscoveredService] = []
        for value in values where value.utf8.count <= 256 {
            guard let endpoint = NetworkEndpoint.parse(value) else { continue }
            for name in names.sorted() {
                let literal = endpoint.host.split(separator: "%")[0]
                let host = literal.hasPrefix("fe80:") ? String(literal) + "%" + name : String(literal)
                guard
                    let address = try? NativeLANBridgeAddress(
                        address: host, port: endpoint.port, interfaceName: name,
                        interfaceExists: { _ in true }), address.isOnLink(in: list)
                else { continue }
                let hint = NativeLANDiscoveredService(instance: "phone-reported", address: address)
                if !result.contains(hint) { result.append(hint) }
                if result.count == 64 { return result }
            }
        }
        return result
    }
    public func services() async -> [NativeLANDiscoveredService] {
        let run = NativeLANBonjourRun(collectionSeconds: collectionSeconds)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Thread.detachNewThread { continuation.resume(returning: run.collect()) }
            }
        } onCancel: {
            run.cancel()
        }
    }
}
struct NativeLANDiscoveryWait {
    let deadline: TimeInterval
    func shouldWait(now: TimeInterval, moreComing: Bool, pending: Int, resolved: Int, hasAddresses: Bool = false)
        -> Bool
    {
        now < deadline && (hasAddresses || moreComing || pending == 0 || resolved < pending)
    }
}
private final class NativeLANBonjourRun: NSObject, NetServiceBrowserDelegate, NetServiceDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var pending: [NetService] = [], records: [String: NativeLANDiscoveredService] = [:]
    private var resolved = Set<ObjectIdentifier>()
    private var moreComing = true
    private let collectionSeconds: TimeInterval
    init(collectionSeconds: TimeInterval) { self.collectionSeconds = collectionSeconds }
    func cancel() { lock.withLock { cancelled = true } }
    func collect() -> [NativeLANDiscoveredService] {
        let browser = NetServiceBrowser()
        let loop = RunLoop.current
        browser.delegate = self
        browser.schedule(in: loop, forMode: .default)
        browser.searchForServices(ofType: RelayIdentity.current.discoveryType, inDomain: "local.")
        let waiting = NativeLANDiscoveryWait(deadline: ProcessInfo.processInfo.systemUptime + collectionSeconds)
        while !lock.withLock({ cancelled }),
            waiting.shouldWait(
                now: ProcessInfo.processInfo.systemUptime,
                moreComing: moreComing, pending: pending.count, resolved: resolved.count, hasAddresses: !records.isEmpty
            )
        {
            _ = loop.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
        browser.stop()
        browser.delegate = nil
        browser.remove(from: loop, forMode: .default)
        pending.forEach {
            $0.stop()
            $0.delegate = nil
            $0.remove(from: loop, forMode: .default)
        }
        if lock.withLock({ cancelled }) { return [] }
        return records.sorted { $0.key < $1.key }.map(\.value)
    }
    private func add(_ service: NativeLANDiscoveredService) {
        if records[service.key].map({ $0.instance == "gateway" }) ?? (records.count < 64) {
            records[service.key] = service
        }
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) { cancel() }
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        self.moreComing = moreComing
        guard pending.count < 32, service.name.utf8.count <= 200 else { return }
        pending.append(service)
        service.delegate = self
        service.schedule(in: .current, forMode: .default)
        service.resolve(withTimeout: 2)
    }
    func netService(_ service: NetService, didNotResolve errorDict: [String: NSNumber]) {
        resolved.insert(ObjectIdentifier(service))
    }
    func netServiceDidResolveAddress(_ service: NetService) {
        resolved.insert(ObjectIdentifier(service))
        guard (1...65_535).contains(service.port) else { return }
        if let gateway = SystemNativeLANServiceDiscovery.gateway(port: UInt16(service.port)) { add(gateway) }
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0 else { return }
        defer { freeifaddrs(interfaces) }
        var names = Set<String>()
        var entry = interfaces
        while let item = entry {
            let name = String(cString: item.pointee.ifa_name)
            let flags = item.pointee.ifa_flags
            if flags & UInt32(IFF_UP) != 0, flags & UInt32(IFF_POINTOPOINT | IFF_LOOPBACK) == 0,
                !["utun", "tun", "ppp", "ipsec", "awdl", "llw"].contains(where: name.hasPrefix)
            {
                names.insert(name)
            }
            entry = item.pointee.ifa_next
        }
        for bytes in service.addresses ?? [] {
            let host: String? = bytes.withUnsafeBytes { raw in
                guard let base = raw.baseAddress, bytes.count >= MemoryLayout<sockaddr>.size else { return nil }
                let socket = base.assumingMemoryBound(to: sockaddr.self)
                guard [sa_family_t(AF_INET), sa_family_t(AF_INET6)].contains(socket.pointee.sa_family),
                    bytes.count
                        >= (socket.pointee.sa_family == sa_family_t(AF_INET)
                            ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
                else { return nil }
                var output = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard
                    getnameinfo(
                        socket, socklen_t(bytes.count), &output, socklen_t(output.count), nil, 0, NI_NUMERICHOST) == 0
                else { return nil }
                return String(cString: output)
            }
            guard let host else { continue }
            for name in names.sorted() {
                let literal = host.split(separator: "%")[0]
                let scoped = literal.hasPrefix("fe80:") ? String(literal) + "%" + name : String(literal)
                if let address = try? NativeLANBridgeAddress(
                    address: scoped, port: UInt16(service.port), interfaceName: name)
                {
                    add(.init(instance: service.name, address: address))
                }
            }
        }
    }
}

public enum SystemNativeLANTransport {
    public static func make(
        address: NativeLANBridgeAddress, limits: NativeLANBridgeTransport.Limits = .init(),
        onWaiting: (@Sendable ([String: String]) -> Void)? = nil
    ) async throws -> any LocalBridgeTransport {
        let selection = NativeLANInterfaceSelection(name: address.interfaceName)
        let interface = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { selection.start($0) }
        } onCancel: {
            selection.finish(nil)
        }
        try Task.checkCancellation()
        return try NativeLANBridgeTransport(
            address: address, interface: interface, limits: limits, onWaiting: onWaiting)
    }
}
final class NativeLANInterfaceSelection: @unchecked Sendable {
    private let lock = NSLock(), queue = DispatchQueue(label: "local.androidrelay.native-interface")
    private let name: String
    private var monitors: [NWPathMonitor] = []
    private var waiter: CheckedContinuation<NWInterface, Error>?
    private var finished = false
    init(name: String) { self.name = name }
    static func matches(name: String, type: NWInterface.InterfaceType, approved: String) -> Bool {
        name == approved
    }
    func start(_ continuation: CheckedContinuation<NWInterface, Error>) {
        let values = [NWPathMonitor()]
        let stopped = lock.withLock {
            if finished { return true }
            waiter = continuation
            monitors = values
            return false
        }
        if stopped {
            continuation.resume(throwing: CancellationError())
            return
        }
        for monitor in values {
            monitor.pathUpdateHandler = { [weak self] path in
                guard let self,
                    let interface = path.availableInterfaces.first(where: {
                        Self.matches(name: $0.name, type: $0.type, approved: self.name)
                    })
                else { return }
                self.finish(interface)
            }
            monitor.start(queue: queue)
        }
        queue.asyncAfter(deadline: .now() + 2) { [self] in finish(nil) }
    }
    func finish(_ interface: NWInterface?) {
        let detached = lock.withLock { () -> (CheckedContinuation<NWInterface, Error>?, [NWPathMonitor]) in
            guard !finished else { return (nil, []) }
            finished = true
            let result = (waiter, monitors)
            waiter = nil
            monitors = []
            return result
        }
        detached.1.forEach { $0.cancel() }
        if let interface {
            detached.0?.resume(returning: interface)
        } else {
            detached.0?.resume(throwing: NativeLANBridgeError.addressScope)
        }
    }
}
