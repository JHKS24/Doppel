import Foundation

struct GatewayReceivedVideoRate {
    private let window: TimeInterval = 2
    private var started = false
    private var ignoreUntil: TimeInterval = .infinity
    private var samples: [(time: TimeInterval, bytes: UInt64)] = []
    private var lastVideoAt: TimeInterval?
    private var previousBytes: UInt64?
    private(set) var hasProgress = false

    init() {}

    mutating func videoReceived(at now: TimeInterval) {
        lastVideoAt = now
        guard !started else { return }
        started = true
        reset(at: now)
    }

    func isActive(at now: TimeInterval) -> Bool {
        guard let lastVideoAt else { return false }
        return now >= lastVideoAt && now - lastVideoAt < window
    }

    mutating func reset(at now: TimeInterval) {
        ignoreUntil = now + window
        samples.removeAll(keepingCapacity: true)
        previousBytes = nil
        hasProgress = false
    }

    mutating func sample(bytes: UInt64, at now: TimeInterval) -> Double? {
        hasProgress = previousBytes.map { bytes > $0 } == true && isActive(at: now)
        previousBytes = bytes
        guard started, now >= ignoreUntil else { return nil }
        if let last = samples.last, now <= last.time || bytes < last.bytes {
            samples.removeAll(keepingCapacity: true)
        }
        samples.append((now, bytes))
        while samples.count > 1, samples[1].time <= now - window {
            samples.removeFirst()
        }
        guard let first = samples.first, now - first.time >= window else { return nil }
        return Double(bytes - first.bytes) * 8 / (now - first.time)
    }
}
