import AndroidRelayCore
import Darwin
import Foundation

@MainActor final class GoogleScreenBitrateControl {
    private let session: String
    private let send: @MainActor (GoogleScreenMediaSignal) async throws -> Void
    private var localMbps: Int
    private var internetMbps: Int
    private var startMbps: Int?
    private let minimumMbps: Int
    private var carrier: MirrorVideoCarrier?
    private var stopped = false
    private var rejection: (count: Int, retryAt: ContinuousClock.Instant)?
    private let now: () -> ContinuousClock.Instant
    private var pending: (id: String, bitrate: Int, reply: AsyncStream<GoogleScreenMediaSignal>.Continuation)?
    private(set) var failure: GatewayError?
    private(set) var applied: MirrorLiveBitrateCap?
    var onChange: () -> Void = {}
    var current: MirrorLiveBitrateCap? {
        carrier.map {
            let target = $0 == .local ? localMbps : internetMbps
            return .init(carrier: $0, megabits: startMbps == target ? target : max(minimumMbps, target))
        }
    }

    init(
        session: String, localMbps: Int, internetMbps: Int, startMbps: Int? = nil, phoneVersion: Int64? = nil,
        now: @escaping () -> ContinuousClock.Instant = { .now },
        send: @escaping @MainActor (GoogleScreenMediaSignal) async throws -> Void
    ) {
        self.now = now
        self.session = session
        self.localMbps = localMbps
        self.internetMbps = internetMbps
        minimumMbps = (phoneVersion ?? 0) >= 293 ? 1 : ScrcpyOptions.minimumLiveBitRateMbps
        self.startMbps = startMbps ?? max(localMbps, internetMbps)
        self.send = send
    }
    func updateCarrier(_ value: MirrorVideoCarrier?) async {
        guard !stopped else { return }
        if carrier != value {
            carrier = value
            pending?.reply.finish()
            pending = nil
            rejection = nil
            failure = nil
            onChange()
        }
        await retryIfNeeded()
    }
    func retryIfNeeded() async {
        guard let current, pending == nil, applied != current else { return }
        if current.megabits < ScrcpyOptions.minimumLiveBitRateMbps, (applied?.megabits ?? startMbps) == current.megabits
        {
            applied = current
            failure = nil
            onChange()
            return
        }
        if let rejection, now() < rejection.retryAt { return }
        _ = await apply()
    }
    func setCap(_ megabits: Int, for carrier: MirrorVideoCarrier) async -> Bool {
        guard !stopped, self.carrier != nil, (minimumMbps...20).contains(megabits) else { return false }
        if carrier == .local { localMbps = megabits } else { internetMbps = megabits }
        guard self.carrier == carrier else { return false }
        rejection = nil
        failure = nil
        onChange()
        return await apply()
    }
    private func apply() async -> Bool {
        guard let cap = current else { return false }
        startMbps = nil
        let request = GoogleScreenMediaSignal(
            session: session, type: .bitrate,
            bitrate: cap.megabits * 1_000_000, requestID: UUID().uuidString.lowercased())
        let (responses, reply) = AsyncStream<GoogleScreenMediaSignal>.makeStream()
        pending?.reply.finish()
        applied = nil
        pending = (request.requestID!, request.bitrate!, reply)
        let result: GoogleScreenMediaSignal?
        do {
            result = try await withOperationDeadline(timeout: .seconds(3)) { [send] in
                try await send(request)
                var iterator = responses.makeAsyncIterator()
                return await iterator.next()
            }
        } catch { result = nil }
        reply.finish()
        guard pending?.id == request.requestID else { return false }
        pending = nil
        failure = result == nil ? .timedOut : result?.reason == nil ? nil : .rejected(.unavailable)
        if result?.reason != nil {
            let count = (rejection?.count ?? 0) + 1
            rejection = (count, now() + .seconds(TransportProbeSchedule.delay(afterFailure: count)))
        } else {
            rejection = nil
        }
        if failure == nil { applied = cap }
        onChange()
        return failure == nil
    }
    func receive(_ signal: GoogleScreenMediaSignal) {
        guard signal.type == .bitrateApplied, signal.session == session,
            signal.requestID == pending?.id, signal.bitrate == pending?.bitrate
        else { return }
        pending?.reply.yield(signal)
        pending?.reply.finish()
    }
    func stop() {
        stopped = true
        carrier = nil
        applied = nil
        pending?.reply.finish()
        pending = nil
        onChange()
    }

    nonisolated static func carrier(
        local: String, remote: String,
        onLAN: (String) -> Bool = onAttachedLAN
    ) -> MirrorVideoCarrier? {
        let local = local.split(separator: " ")
        let remote = remote.split(separator: " ")
        guard local.count >= 8, remote.count >= 8, local[6] == "typ", remote[6] == "typ" else { return nil }
        if local[7] == "relay" || remote[7] == "relay" { return .internet }
        return onLAN(String(remote[4])) ? .local : .internet
    }
    nonisolated private static func onAttachedLAN(_ host: String) -> Bool {
        if host.hasSuffix(".local") { return true }
        let family = host.contains(":") ? AF_INET6 : AF_INET
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0 else { return false }
        defer { freeifaddrs(interfaces) }
        func bytes(_ address: UnsafeMutablePointer<sockaddr>) -> [UInt8] {
            if family == AF_INET6 {
                return withUnsafeBytes(
                    of: UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in6.self).pointee.sin6_addr
                ) { Array($0) }
            }
            return withUnsafeBytes(
                of: UnsafeRawPointer(address).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
            ) { Array($0) }
        }
        var current = interfaces
        while let item = current {
            defer { current = item.pointee.ifa_next }
            let info = item.pointee
            guard info.ifa_flags & UInt32(IFF_UP) != 0, info.ifa_flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0,
                let address = info.ifa_addr, Int32(address.pointee.sa_family) == family, let mask = info.ifa_netmask
            else { continue }
            let name = String(cString: info.ifa_name)
            if isAttachedSubnet(
                host, address: bytes(address), mask: bytes(mask),
                interfaceName: name, interfaceIndex: if_nametoindex(info.ifa_name))
            {
                return true
            }
        }
        return false
    }
    nonisolated static func isAttachedSubnet(
        _ host: String, address: [UInt8], mask: [UInt8],
        interfaceName: String, interfaceIndex: UInt32
    ) -> Bool {
        let parts = host.split(separator: "%", omittingEmptySubsequences: false)
        let family = host.contains(":") ? AF_INET6 : AF_INET
        guard parts.count == 1 || (parts.count == 2 && family == AF_INET6 && !parts[1].isEmpty) else { return false }
        if parts.count == 2 {
            let scope = String(parts[1])
            guard scope == interfaceName || (interfaceIndex != 0 && UInt32(scope) == interfaceIndex) else {
                return false
            }
        }
        var target = [UInt8](repeating: 0, count: family == AF_INET6 ? 16 : 4)
        guard inet_pton(family, String(parts[0]), &target) == 1,
            target.count == address.count, target.count == mask.count,
            mask.contains(where: { $0 != 0 }), target != address
        else { return false }
        return target.indices.allSatisfy { target[$0] & mask[$0] == address[$0] & mask[$0] }
    }

}
