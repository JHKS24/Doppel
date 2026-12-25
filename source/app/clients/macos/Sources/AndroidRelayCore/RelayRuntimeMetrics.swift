import Foundation

public final class RelayRuntimeMetrics: @unchecked Sendable {
    public static let shared = RelayRuntimeMetrics()
    private struct Bucket {
        var counts: [String: Int] = [:]
        var maxima: [String: Double] = [:]
        var samples: [String: [Double]] = [:]
        var bytes: [String: (reads: Int, bytes: Int)] = [:]
    }
    private let lock = NSLock()
    private var buckets: [Int: Bucket] = [:]
    private var lastPrunedMinute: Int?
    private let startedAt: Date
    public init(now: Date = Date()) { startedAt = now }
    public func transferred(_ name: String, bytes: Int, at now: Date = Date()) {
        guard Self.valid(name), bytes >= 0 else { return }
        lock.withLock {
            let minute = prune(at: now)
            guard buckets[minute]?.bytes[name] != nil || (buckets[minute]?.bytes.count ?? 0) < 256 else { return }
            buckets[minute, default: Bucket()].bytes[name, default: (0, 0)].reads += 1
            buckets[minute]?.bytes[name]?.bytes += bytes
        }
    }
    public func traffic(at now: Date = Date()) -> [String: (reads: Int, bytes: Int)] {
        let minute = Int(now.timeIntervalSince1970 / 60)
        var result: [String: (reads: Int, bytes: Int)] = [:]
        for (time, bucket) in lock.withLock({ buckets }) where time > minute - 60 && time <= minute {
            for (name, value) in bucket.bytes {
                result[name, default: (0, 0)].reads += value.reads
                result[name]?.bytes += value.bytes
            }
        }
        return result
    }
    private static func valid(_ name: String) -> Bool {
        name.utf8.count <= 80 && !name.isEmpty && name.allSatisfy { $0.isASCII && ($0.isLetter || $0 == ".") }
    }
    private func prune(at now: Date) -> Int {
        let minute = Int(now.timeIntervalSince1970 / 60)
        if lastPrunedMinute != minute {
            buckets = buckets.filter { $0.key > minute - 60 && $0.key <= minute }
            lastPrunedMinute = minute
        }
        return minute
    }
    public func record(_ name: String, maximum: Double? = nil, at now: Date = Date()) {
        guard Self.valid(name),
            maximum == nil || (maximum!.isFinite && maximum! >= 0)
        else { return }
        lock.lock()
        defer { lock.unlock() }
        let minute = prune(at: now)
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
        let received = traffic(at: now).sorted { ($0.value.bytes, $1.key) > ($1.value.bytes, $0.key) }
            .map { "traffic.\($0.key) count=\($0.value.reads) bytes=\($0.value.bytes)" }
        let counts = value.counts.keys.sorted().map { "\($0)=\(value.counts[$0]!)" }
        let maxima = value.maxima.keys.sorted().map { "\($0).max=\(String(format: "%.3f", value.maxima[$0]!))" }
        let quantiles = value.p50.keys.sorted().map {
            "\($0).p50=\(String(format: "%.3f", value.p50[$0]!)) p95=\(String(format: "%.3f", value.p95[$0]!))"
        }
        return
            ([
                "window.observedSeconds=\(value.observedSeconds) window.bucketSeconds=60 duration.samplesPerMinuteMax=64",
                "process.managedAdb.lastFullMinute=\(value.adbLastMinute)",
            ] + received + counts + maxima + quantiles).joined(separator: "\n")
    }
}
