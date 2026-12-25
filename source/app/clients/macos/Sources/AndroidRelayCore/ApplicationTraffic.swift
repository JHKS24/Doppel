import Foundation

public struct ApplicationTrafficTotals: Codable, Equatable, Sendable {
    public let sentBytes: UInt64
    public let receivedBytes: UInt64
    public init(sentBytes: UInt64, receivedBytes: UInt64) {
        self.sentBytes = sentBytes
        self.receivedBytes = receivedBytes
    }
}
public struct ApplicationTrafficObservation: Codable, Equatable, Sendable {
    public let totals: ApplicationTrafficTotals
    public let observedAtUptime: Double
    public init(totals: ApplicationTrafficTotals, observedAtUptime: Double) {
        self.totals = totals
        self.observedAtUptime = observedAtUptime
    }
}
public enum ApplicationTrafficRoute: String, Codable, Sendable {
    case adbLocal, nativeLAN, webSocket, nativePeer, googleVideo
}
public enum ApplicationTrafficBasis: String, Codable, Sendable {
    case framedBridgePayload, webSocketPayload, sctpApplicationPayload, googleRTPAndControlPayload
}
public struct ApplicationTrafficRow: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case initial, active, reset, unknown }
    public let ownerID: UUID
    public let route: ApplicationTrafficRoute
    public let basis: ApplicationTrafficBasis
    public let totals: ApplicationTrafficTotals?
    public let sentBytesPerSecond: Double?
    public let receivedBytesPerSecond: Double?
    public let sampleIntervalSeconds: Double?
    public let state: State
}
public struct ApplicationTrafficSnapshot: Codable, Equatable, Sendable {
    public let sampledAtUptime: Double
    public let rows: [ApplicationTrafficRow]
    public var hasUnknownSources: Bool { rows.contains { $0.totals == nil } }
    public var totals: ApplicationTrafficTotals? { rows.isEmpty || hasUnknownSources ? nil : measuredTotals }
    public var measuredTotals: ApplicationTrafficTotals {
        .init(
            sentBytes: rows.reduce(0) { trafficAdd($0, $1.totals?.sentBytes ?? 0) },
            receivedBytes: rows.reduce(0) { trafficAdd($0, $1.totals?.receivedBytes ?? 0) })
    }
    public var sentBytesPerSecond: Double? {
        rows.isEmpty || rows.contains { $0.sentBytesPerSecond == nil }
            ? nil : rows.reduce(0) { $0 + $1.sentBytesPerSecond! }
    }
    public var receivedBytesPerSecond: Double? {
        rows.isEmpty || rows.contains { $0.receivedBytesPerSecond == nil }
            ? nil : rows.reduce(0) { $0 + $1.receivedBytesPerSecond! }
    }
    public let coverageNote: String
}
private func trafficAdd(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
    let result = lhs.addingReportingOverflow(rhs)
    return result.overflow ? .max : result.partialValue
}

public final class ApplicationTrafficSource: @unchecked Sendable {
    public let ownerID = UUID()
    public let route: ApplicationTrafficRoute
    public let basis: ApplicationTrafficBasis
    private let lock = NSLock()
    private var totals = ApplicationTrafficTotals(sentBytes: 0, receivedBytes: 0)
    private var retired = false
    private let provider: (@Sendable () async -> ApplicationTrafficTotals?)?
    private let observationProvider: (@Sendable () async -> ApplicationTrafficObservation?)?
    public init(
        route: ApplicationTrafficRoute, basis: ApplicationTrafficBasis,
        registry: ApplicationTrafficRegistry = .shared,
        provider: (@Sendable () async -> ApplicationTrafficTotals?)? = nil,
        observationProvider: (@Sendable () async -> ApplicationTrafficObservation?)? = nil
    ) {
        self.route = route
        self.basis = basis
        self.provider = provider
        self.observationProvider = observationProvider
        registry.register(self)
    }
    public func sent(_ bytes: Int) {
        guard bytes > 0 else { return }
        lock.withLock {
            guard !retired else { return }
            totals = .init(sentBytes: trafficAdd(totals.sentBytes, UInt64(bytes)), receivedBytes: totals.receivedBytes)
        }
    }
    public func received(_ bytes: Int) {
        guard bytes > 0 else { return }
        lock.withLock {
            guard !retired else { return }
            totals = .init(sentBytes: totals.sentBytes, receivedBytes: trafficAdd(totals.receivedBytes, UInt64(bytes)))
        }
    }
    public func replaceTotals(_ value: ApplicationTrafficTotals) { lock.withLock { if !retired { totals = value } } }
    public func retire() { lock.withLock { retired = true } }
    fileprivate var isRetired: Bool { lock.withLock { retired } }
    fileprivate func read(at now: Double?) async -> ApplicationTrafficObservation? {
        guard !isRetired else { return nil }
        let result: ApplicationTrafficObservation?
        if let observationProvider {
            result = await observationProvider()
        } else {
            let value: ApplicationTrafficTotals?
            if let provider { value = await provider() } else { value = lock.withLock { totals } }
            result = value.map { .init(totals: $0, observedAtUptime: now ?? ProcessInfo.processInfo.systemUptime) }
        }
        return isRetired ? nil : result
    }
}

public final class ApplicationTrafficRegistry: @unchecked Sendable {
    public static let shared = ApplicationTrafficRegistry()
    private struct WeakSource { weak var value: ApplicationTrafficSource? }
    private struct Previous {
        let at: Double
        let totals: ApplicationTrafficTotals
    }
    private let lock = NSLock()
    private var sources: [UUID: WeakSource] = [:]
    private var previous: [UUID: Previous] = [:]
    private var generation: UInt64 = 0
    public init() {}
    fileprivate func register(_ source: ApplicationTrafficSource) {
        lock.withLock {
            sources = sources.filter { $0.value.value != nil && $0.value.value?.isRetired == false }
            sources[source.ownerID] = .init(value: source)
        }
    }
    public func resetSampling() {
        lock.withLock {
            generation &+= 1
            previous.removeAll()
        }
    }
    public func sample(at suppliedTime: Double? = nil, maximumGap: Double = 6) async -> ApplicationTrafficSnapshot {
        let (token, current) = lock.withLock {
            sources = sources.filter { $0.value.value != nil && $0.value.value?.isRetired == false }
            return (generation, sources.values.compactMap(\.value))
        }
        var readings: [(ApplicationTrafficSource, ApplicationTrafficObservation?)] = []
        for source in current { readings.append((source, await source.read(at: suppliedTime))) }
        let now = suppliedTime ?? ProcessInfo.processInfo.systemUptime
        return lock.withLock {
            guard generation == token, now.isFinite, now >= 0 else {
                return .init(
                    sampledAtUptime: now.isFinite && now >= 0 ? now : 0, rows: [], coverageNote: "sampling-invalidated")
            }
            var rows: [ApplicationTrafficRow] = []
            var live = Set<UUID>()
            for (source, observation) in readings where !source.isRetired {
                let valid = observation.flatMap { $0.observedAtUptime.isFinite && $0.observedAtUptime >= 0 ? $0 : nil }
                let totals = valid?.totals
                live.insert(source.ownerID)
                let old = previous[source.ownerID]
                var state: ApplicationTrafficRow.State = totals == nil ? .unknown : .initial
                var sent: Double?
                var received: Double?
                var interval: Double?
                if let totals, let observation = valid {
                    if let old {
                        state = .reset
                        let elapsed = observation.observedAtUptime - old.at
                        if elapsed == 0 {
                            state = .unknown
                        } else if elapsed > 0, elapsed <= maximumGap, totals.sentBytes >= old.totals.sentBytes,
                            totals.receivedBytes >= old.totals.receivedBytes
                        {
                            interval = elapsed
                            sent = Double(totals.sentBytes - old.totals.sentBytes) / elapsed
                            received = Double(totals.receivedBytes - old.totals.receivedBytes) / elapsed
                            state = .active
                        }
                    }
                    if old?.at != observation.observedAtUptime {
                        previous[source.ownerID] = .init(at: observation.observedAtUptime, totals: totals)
                    }
                } else {
                    previous[source.ownerID] = nil
                }
                rows.append(
                    .init(
                        ownerID: source.ownerID, route: source.route, basis: source.basis, totals: totals,
                        sentBytesPerSecond: sent, receivedBytesPerSecond: received, sampleIntervalSeconds: interval,
                        state: state))
            }
            previous = previous.filter { live.contains($0.key) }
            rows.sort { $0.ownerID.uuidString < $1.ownerID.uuidString }
            return .init(
                sampledAtUptime: now, rows: rows,
                coverageNote:
                    "current-process-owned-layer-payload-counters; excludes-Lab-helper-OS-wire-headers-and-uninstrumented-paths; RTP-retransmission-payload-may-be-included"
            )
        }
    }
}
