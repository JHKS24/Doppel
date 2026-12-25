import Darwin
import Foundation
import Network
import dnssd

public struct ADBDiscoveredService: Equatable, Sendable {
    public let instance: String
    public let type: String
    public let endpoint: NetworkEndpoint
    public var phoneName: String?
    public var supportsConnection: Bool { WirelessSetupContract.endpoint(endpoint.description) != nil }
    public var name: String { instance + "." + type }
    public var listing: String { "\(instance)\t\(type)\t\(endpoint.description)" }
    public var hardwareSerial: String? {
        guard type == "_adb-tls-connect._tcp", instance.hasPrefix("adb-"),
            let split = instance.dropFirst(4).lastIndex(of: "-")
        else { return nil }
        let value = String(instance[instance.index(instance.startIndex, offsetBy: 4)..<split])
        return value.isEmpty ? nil : value
    }
    public init?(instance: String, type: String, endpoint: NetworkEndpoint) {
        let type = type.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard ["_adb-tls-connect._tcp", "_adb-tls-pairing._tcp", "_adb._tcp"].contains(type),
            Self.isValidInstance(instance),
            WirelessSetupContract.endpoint(endpoint.description) != nil || Self.isIPv6(endpoint.host),
            !endpoint.host.hasPrefix("169.254.")
        else { return nil }
        self.instance = instance
        self.type = type
        self.endpoint = endpoint
    }
    static func phoneName(txtRecord: Data?) -> String? {
        guard let txtRecord else { return nil }
        let fields = NetService.dictionary(fromTXTRecord: txtRecord)
        for key in ["given_name", "name"] {
            guard let bytes = fields[key], bytes.count <= 256, let text = String(data: bytes, encoding: .utf8) else {
                continue
            }
            let name = String(
                String.UnicodeScalarView(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { return String(name.prefix(64)) }
        }
        return nil
    }
    static func isValidInstance(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 200
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }
    private static func isIPv6(_ host: String) -> Bool {
        let parts = host.split(separator: "%", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count),
            parts.count == 1
                || (!parts[1].isEmpty && parts[1].count <= 32
                    && parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }))
        else { return false }
        var address = in6_addr()
        return inet_pton(AF_INET6, String(parts[0]), &address) == 1 && host != "::" && host != "::1"
    }
    public static func hardwareSerial(from serial: String) -> String? {
        let suffix = "._adb-tls-connect._tcp"
        let hardware: String
        if serial.hasPrefix("adb-"), serial.hasSuffix(suffix) {
            let instance = String(serial.dropFirst(4).dropLast(suffix.count))
            guard let split = instance.lastIndex(of: "-") else { return nil }
            hardware = String(instance[..<split])
        } else {
            hardware = serial
        }
        return hardware.isEmpty ? nil : hardware
    }
    public func matches(serial: String) -> Bool {
        guard type == "_adb-tls-connect._tcp", let hardware = Self.hardwareSerial(from: serial) else { return false }
        return instance.hasPrefix("adb-" + hardware + "-")
    }
    public static func parse(_ text: String) -> [Self] {
        guard text.utf8.count <= 65_536 else { return [] }
        return text.split(whereSeparator: \.isNewline).prefix(128).compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard fields.count == 3, let endpoint = NetworkEndpoint.parse(fields[2]) else { return nil }
            return Self(instance: fields[0], type: fields[1], endpoint: endpoint)
        }
    }
    public static func union(_ groups: [[Self]]) -> [Self] {
        var result: [Self] = []
        for value in groups.flatMap({ $0 }) where !result.contains(value) {
            if result.count == 128 { break }
            result.append(value)
        }
        return result.sorted { $0.listing < $1.listing }
    }
}

public protocol ADBServiceDiscovering: Sendable {
    func services() async -> [ADBDiscoveredService]
}

@MainActor public final class ADBServiceWatcher {
    private var browser: NWBrowser?
    private let begin: @MainActor (NWBrowser) -> Void
    public convenience init() {
        self.init { $0.start(queue: DispatchQueue(label: "local.androidrelay.adb-discovery-events")) }
    }
    init(begin: @escaping @MainActor (NWBrowser) -> Void) { self.begin = begin }
    nonisolated static func accessDenied(_ state: NWBrowser.State) -> Bool? {
        switch state {
        case .waiting(let error), .failed(let error): error == .dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied))
        case .ready: false
        default: nil
        }
    }
    public func start(
        accessDenied: @escaping @MainActor @Sendable (Bool) -> Void,
        changed: @escaping @MainActor @Sendable (Set<String>) -> Void
    ) {
        guard browser == nil else { return }
        let next = NWBrowser(for: .bonjour(type: "_adb-tls-connect._tcp", domain: "local."), using: .tcp)
        next.browseResultsChangedHandler = { _, changes in
            guard !changes.isEmpty else { return }
            let announced = Set(
                changes.compactMap { change -> String? in
                    let result: NWBrowser.Result
                    switch change {
                    case .added(let new), .changed(_, let new, _): result = new
                    default: return nil
                    }
                    guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                    return name
                })
            Task { @MainActor in changed(announced) }
        }
        next.stateUpdateHandler = { [weak self, weak next] state in
            guard let denied = Self.accessDenied(state) else { return }
            Task { @MainActor in
                accessDenied(denied)
                if case .failed = state, let self, self.browser === next { self.stop() }
            }
        }
        browser = next
        begin(next)
    }
    public func stop() {
        browser?.cancel()
        browser = nil
    }
    deinit { browser?.cancel() }
}

struct ADBDiscoveryWindow {
    let browseUntil: TimeInterval
    let resolveUntil: TimeInterval
    init(start: TimeInterval, duration: TimeInterval) {
        browseUntil = start + duration
        resolveUntil = start + duration * 2
    }
    func collecting(at now: TimeInterval, pending: Bool) -> Bool {
        now < browseUntil || (pending && now < resolveUntil)
    }
}

public struct SystemADBServiceDiscovery: ADBServiceDiscovering {
    private let duration: TimeInterval
    public init(duration: TimeInterval = 2) { self.duration = min(3, max(0.05, duration)) }
    public func services() async -> [ADBDiscoveredService] {
        let run = BonjourADBRun(duration: duration)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Thread.detachNewThread { continuation.resume(returning: run.collect()) }
            }
        } onCancel: {
            run.cancel()
        }
    }
}

private final class BonjourADBRun: NSObject, NetServiceBrowserDelegate, NetServiceDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private let duration: TimeInterval
    private var browsers: [NetServiceBrowser] = []
    private var pending: [NetService] = []
    private var records: [ADBDiscoveredService] = []
    private var resolving = Set<ObjectIdentifier>()
    init(duration: TimeInterval) { self.duration = duration }
    func cancel() { lock.withLock { cancelled = true } }
    func collect() -> [ADBDiscoveredService] {
        guard !lock.withLock({ cancelled }) else { return [] }
        let window = ADBDiscoveryWindow(start: ProcessInfo.processInfo.systemUptime, duration: duration)
        let loop = RunLoop.current
        for type in ["_adb-tls-connect._tcp.", "_adb-tls-pairing._tcp.", "_adb._tcp."] {
            let browser = NetServiceBrowser()
            browser.delegate = self
            browser.schedule(in: loop, forMode: .default)
            browsers.append(browser)
            browser.searchForServices(ofType: type, inDomain: "local.")
        }
        var browsing = true
        while window.collecting(at: ProcessInfo.processInfo.systemUptime, pending: !resolving.isEmpty)
            && !lock.withLock({ cancelled })
        {
            if browsing, ProcessInfo.processInfo.systemUptime >= window.browseUntil {
                browsers.forEach { $0.stop() }
                browsing = false
            }
            guard loop.run(mode: .default, before: Date().addingTimeInterval(0.05)) else { break }
        }
        for browser in browsers {
            browser.stop()
            browser.delegate = nil
            browser.remove(from: loop, forMode: .default)
        }
        for service in pending {
            service.stop()
            service.delegate = nil
            service.remove(from: loop, forMode: .default)
        }
        browsers = []
        pending = []
        return lock.withLock({ cancelled }) ? [] : ADBDiscoveredService.union([records])
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard pending.count < 48, ADBDiscoveredService.isValidInstance(service.name) else { return }
        pending.append(service)
        resolving.insert(ObjectIdentifier(service))
        service.delegate = self
        service.schedule(in: .current, forMode: .default)
        service.resolve(withTimeout: duration)
    }
    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        resolving.remove(ObjectIdentifier(sender))
    }
    func netServiceDidResolveAddress(_ service: NetService) {
        guard (1...65_535).contains(service.port) else {
            resolving.remove(ObjectIdentifier(service))
            return
        }
        for address in service.addresses ?? [] {
            guard address.count >= MemoryLayout<sockaddr_in>.size else { continue }
            let host: String? = address.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return nil }
                let socket = base.assumingMemoryBound(to: sockaddr.self)
                guard
                    socket.pointee.sa_family == sa_family_t(AF_INET)
                        || socket.pointee.sa_family == sa_family_t(AF_INET6)
                            && address.count >= MemoryLayout<sockaddr_in6>.size
                else { return nil }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard
                    getnameinfo(socket, socklen_t(address.count), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
                        == 0
                else { return nil }
                return String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
            if let host,
                var record = ADBDiscoveredService(
                    instance: service.name, type: service.type,
                    endpoint: NetworkEndpoint(host: host, port: UInt16(service.port))), records.count < 128
            {
                record.phoneName = ADBDiscoveredService.phoneName(txtRecord: service.txtRecordData())
                records.append(record)
                if record.supportsConnection { resolving.remove(ObjectIdentifier(service)) }
            }
        }
    }
}
