import Foundation

public final class RelayRuntimeMetrics: @unchecked Sendable {
    public static let shared = RelayRuntimeMetrics()
    private struct Bucket {
        var counts: [String: Int] = [:]
        var maxima: [String: Double] = [:]
        var samples: [String: [Double]] = [:]
    }
    private let lock = NSLock()
    private var buckets: [Int: Bucket] = [:]
    private var lastPrunedMinute: Int?
    private let startedAt: Date
    public init(now: Date = Date()) { startedAt = now }
    public func record(_ name: String, maximum: Double? = nil, at now: Date = Date()) {
        guard name.utf8.count <= 80, !name.isEmpty,
            name.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == ".") }),
            maximum == nil || (maximum!.isFinite && maximum! >= 0)
        else { return }
        lock.lock()
        defer { lock.unlock() }
        let minute = Int(now.timeIntervalSince1970 / 60)
        if lastPrunedMinute != minute {
            buckets = buckets.filter { $0.key > minute - 60 && $0.key <= minute }
            lastPrunedMinute = minute
        }
        guard buckets[minute]?.counts[name] != nil || (buckets[minute]?.counts.count ?? 0) < 256 else { return }
        buckets[minute, default: Bucket()].counts[name, default: 0] += 1
        if let maximum {
            buckets[minute, default: Bucket()].maxima[name] = max(buckets[minute]?.maxima[name] ?? 0, maximum)
            buckets[minute, default: Bucket()].samples[name, default: []].append(maximum)
            let count = buckets[minute]?.samples[name]?.count ?? 0
            if count > 64 { buckets[minute]?.samples[name]?.removeFirst(count - 64) }
        }
    }
    public func snapshot(at now: Date = Date()) -> (
        counts: [String: Int], maxima: [String: Double], p50: [String: Double], p95: [String: Double],
        adbLastMinute: Int, observedSeconds: Int
    ) {
        let minute = Int(now.timeIntervalSince1970 / 60)
        let captured = lock.withLock { buckets }
        var counts: [String: Int] = [:]
        var maxima: [String: Double] = [:]
        var samples: [String: [Double]] = [:]
        for (time, bucket) in captured where time > minute - 60 && time <= minute {
            for (name, value) in bucket.counts { counts[name, default: 0] += value }
            for (name, value) in bucket.maxima { maxima[name] = max(maxima[name] ?? 0, value) }
            for (name, values) in bucket.samples { samples[name, default: []].append(contentsOf: values) }
        }
        let sorted = samples.mapValues { $0.sorted() }
        func percentile(_ p: Double) -> [String: Double] {
            sorted.mapValues { $0[max(0, min($0.count - 1, Int(ceil(Double($0.count) * p)) - 1))] }
        }
        let adbLastMinute = (captured[minute - 1]?.counts ?? [:]).filter {
            $0.key.hasPrefix("process.") && $0.key.hasSuffix(".adb")
        }.values.reduce(0, +)
        return (
            counts, maxima, percentile(0.5), percentile(0.95), adbLastMinute,
            max(0, min(3600, Int(now.timeIntervalSince(startedAt))))
        )
    }
    @concurrent public func summaryAsync(at now: Date = Date()) async -> String { summary(at: now) }

    public func summary(at now: Date = Date()) -> String {
        let value = snapshot(at: now)
        let counts = value.counts.keys.sorted().map { "\($0)=\(value.counts[$0]!)" }
        let maxima = value.maxima.keys.sorted().map { "\($0).max=\(String(format: "%.3f", value.maxima[$0]!))" }
        let quantiles = value.p50.keys.sorted().map {
            "\($0).p50=\(String(format: "%.3f", value.p50[$0]!)) p95=\(String(format: "%.3f", value.p95[$0]!))"
        }
        return
            ([
                "window.observedSeconds=\(value.observedSeconds) window.bucketSeconds=60 duration.samplesPerMinuteMax=64",
                "process.managedAdb.lastFullMinute=\(value.adbLastMinute)",
            ] + counts + maxima + quantiles).joined(separator: "\n")
    }
}
