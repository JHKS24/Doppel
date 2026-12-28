import Foundation

public struct NativeLANCandidateSchedule: Sendable {
    private struct Failure: Sendable {
        var attempts: Int
        var retryAt: TimeInterval
        var persistent: Bool
        var compatibility = false
        var permission = false
        var refusals = 0
    }
    private var failures: [String: Failure] = [:]
    private var discovered: Set<String> = []
    private var cursor = 0
    private var preferred: String?
    public init() {}
    public mutating func reset() { self = Self() }
    public mutating func networkChanged(routeChanged: Bool = true) {
        failures.removeAll()
        if routeChanged { preferred = nil }
    }
    public mutating func discoveryChanged() {
        failures = failures.filter { $0.value.persistent || $0.value.compatibility }
    }
    public mutating func permissionMayHaveChanged() {
        failures = failures.filter { !$0.value.permission }
    }
    public mutating func peerVersionChanged() {
        failures = failures.filter { !$0.value.compatibility }
    }
    public func nextRecoveryDelay(now: TimeInterval) -> TimeInterval? {
        discovered.compactMap { failures[$0] }.filter { !$0.persistent && $0.attempts <= 3 }
            .map { max(0, $0.retryAt - now) }.min()
    }
    public mutating func select(
        _ input: [String], now: TimeInterval, limit: Int = .max,
        completeDiscovery: Bool = true, deferred: Set<String> = []
    ) -> [String] {
        var seen = Set<String>()
        let keys = input.filter { seen.insert($0).inserted }
        if completeDiscovery { discovered = seen } else { discovered.formUnion(seen) }
        if completeDiscovery { failures = failures.filter { !$0.value.persistent || seen.contains($0.key) } }
        guard !keys.isEmpty, limit > 0, now.isFinite else { return [] }
        let count = keys.count
        let start = cursor % count
        var selected: [String] = []
        if let preferred, seen.contains(preferred), eligible(preferred, now: now) { selected.append(preferred) }
        var fallback: [String] = []
        for offset in 0..<count {
            if selected.count >= limit { break }
            let index = (start + offset) % count
            let key = keys[index]
            if completeDiscovery {
                cursor = (index + 1) % count
                if cursor == start { cursor = (start + 1) % count }
            }
            if !selected.contains(key), eligible(key, now: now) {
                if deferred.contains(key) { fallback.append(key) } else { selected.append(key) }
            }
        }
        return Array((selected + fallback).prefix(limit))
    }
    private func eligible(_ key: String, now: TimeInterval) -> Bool {
        guard let failure = failures[key] else { return true }
        return !failure.persistent && now >= failure.retryAt
    }
    public mutating func failed(_ key: String, now: TimeInterval, failure: ConnectionFailure, refused: Bool = false) {
        let refusals = refused ? (failures[key]?.refusals ?? 0) + 1 : 0
        failed(
            key, now: now, persistent: failure == .authentication || failure == .permission || failure == .unsupported)
        failures[key]?.refusals = refusals
        if refusals > 3 { failures[key]?.retryAt = now + min(300, 30 * pow(2, Double(min(refusals, 8) - 3))) }
        if failure == .unsupported {
            failures[key]?.compatibility = true
        }
        failures[key]?.permission = failure == .permission
    }
    public mutating func failed(_ key: String, now: TimeInterval, persistent: Bool) {
        let attempts = min(4, (failures[key]?.attempts ?? 0) + 1)
        let delay: TimeInterval = [0.5, 1, 2, 5][attempts - 1]
        failures[key] = Failure(attempts: attempts, retryAt: now + delay, persistent: persistent)
        if preferred == key { preferred = nil }
    }
    public mutating func succeeded(_ key: String) {
        failures[key] = nil
        preferred = key
    }
}
