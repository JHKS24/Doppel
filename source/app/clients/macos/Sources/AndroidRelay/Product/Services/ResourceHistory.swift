import Compression
import CryptoKit
import Darwin
import Foundation

enum ResourceMetric: String, Codable, CaseIterable, Sendable {
    case cpu, memory, gpu, cpuPower, diskRead, diskWrite
    var isDiskIO: Bool { self == .diskRead || self == .diskWrite }
}
enum ResourcePeriod: String, CaseIterable, Sendable {
    case day, week, month
    var seconds: TimeInterval { Double(self == .day ? 1 : self == .week ? 7 : 30) * 86400 }
}
struct ResourceMonitorOptions: Codable, Equatable, Sendable {
    var visibleMetrics: Set<ResourceMetric> = Set(ResourceMetric.allCases)
    var intervalSeconds = 2
    var recordEnabled = false
    var backgroundRecordEnabled = false
    var retentionDays = 90
    var maximumBytes = 32 * 1024 * 1024
    func validated() -> Self {
        var v = self
        if v.visibleMetrics.isEmpty { v.visibleMetrics = [.cpu, .memory, .gpu] }
        if ![1, 2, 5, 10, 30].contains(v.intervalSeconds) { v.intervalSeconds = 2 }
        if ![7, 30, 90].contains(v.retentionDays) { v.retentionDays = 90 }
        if ![16, 32, 64].map({ $0 * 1024 * 1024 }).contains(v.maximumBytes) { v.maximumBytes = 32 * 1024 * 1024 }
        return v
    }
}
struct ResourceMetricSummary: Codable, Equatable, Sendable {
    var weightedSum = 0.0, weight = 0.0
    var maximum: Double?
    var sampleCount = 0
    var coverageSeconds = 0.0
    var average: Double? { weight > 0 ? weightedSum / weight : nil }
    mutating func add(_ value: Double, seconds: Double) {
        guard value.isFinite, value >= 0, value <= 1e30, seconds.isFinite, seconds >= 0 else { return }
        let w = seconds
        weightedSum += value * w
        weight += w
        sampleCount += 1
        maximum = max(maximum ?? value, value)
        coverageSeconds += seconds
    }
    mutating func merge(_ v: Self) {
        weightedSum += v.weightedSum
        weight += v.weight
        sampleCount += v.sampleCount
        coverageSeconds += v.coverageSeconds
        if let m = v.maximum { maximum = max(maximum ?? m, m) }
    }
}
struct ResourceHistoryPoint: Codable, Equatable, Sendable {
    var start: Date, end: Date
    var segment: String
    var metrics: [ResourceMetric: ResourceMetricSummary]
    var measurementIdentity: String? = nil
}
struct ResourceHistoryWindow: Sendable {
    let start: Date, end: Date
    let points: [ResourceHistoryPoint]
    let metrics: [ResourceMetric: ResourceMetricSummary]
    var summaryUnavailableReason: String? = nil
}
struct ResourceHistoryComparison: Sendable {
    let current: ResourceHistoryWindow, previous: ResourceHistoryWindow
    var unavailableReason: String? = nil
}

actor ResourceHistoryStore {
    private struct ClockState: Codable {
        var epoch: String
        var wall: Double
        var monotonic: Double
    }
    private struct Shard: Codable {
        var version = 1
        var points: [ResourceHistoryPoint]
        var clockState: ClockState? = nil
    }
    private let root: URL
    private let build: String
    private var dirty: [Int64: [ResourceHistoryPoint]] = [:]
    private var last: (wall: Double, mono: Double, scope: String)?
    private var segment = UUID().uuidString
    private var measurementIdentity = UUID().uuidString
    private var measurementBasis: String?
    private var clockEpoch = "initial"
    private var clockReference: (wall: Double, mono: Double)?
    private var clockAnchorHour: Int64?
    private var persistedClockEpoch = "initial"
    private var runGeneration: UInt64 = 0
    private var finishedGeneration: UInt64?
    private var lastFlush = -Double.infinity
    private var cached: (hour: Int64, stamp: ReceivedFileMetadata, points: [ResourceHistoryPoint])?
    private var initialized = false
    private var rolledHours = Set<Int64>()
    private(set) var unavailableReason: String?
    private(set) var filesystemPasses = 0
    init(root: URL, build: String = "test") {
        self.root = root
        self.build = build
    }
    private func verifyAncestors() throws {
        filesystemPasses += 1
        var path = ""
        for component in root.path.split(separator: "/") {
            path += "/" + component
            var info = stat()
            let result = path.withCString { lstat($0, &info) }
            if result != 0 {
                guard errno == ENOENT else { throw CocoaError(.fileReadNoPermission) }
                continue
            }
            if (info.st_mode & S_IFMT) == S_IFLNK {
                let expected = ["/var": "/private/var", "/tmp": "/private/tmp", "/etc": "/private/etc"][path]
                let target = try FileManager.default.destinationOfSymbolicLink(atPath: path)
                guard let expected, target == expected || target == String(expected.dropFirst()) else {
                    throw CocoaError(.fileWriteNoPermission)
                }
            } else {
                guard (info.st_mode & S_IFMT) == S_IFDIR else { throw CocoaError(.fileWriteNoPermission) }
            }
        }
    }
    private func prepare() throws {
        try verifyAncestors()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try verifyAncestors()
        if !initialized {
            if let anchor = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                .compactMap(hour).max()
            {
                clockAnchorHour = anchor
                let latest = url(anchor)
                if let size = try? regularSize(latest), size <= 1024 * 1024,
                    let clock = try? decodeShard(at: latest).clockState,
                    !clock.epoch.isEmpty, clock.epoch.count <= 64, clock.wall.isFinite, clock.wall >= 0,
                    clock.wall <= 32_503_680_000, clock.monotonic.isFinite, clock.monotonic >= 0
                {
                    clockEpoch = clock.epoch
                    persistedClockEpoch = clock.epoch
                    clockReference = (clock.wall, clock.monotonic)
                }
            }
            initialized = true
        }
    }
    private var currentClockState: ClockState? {
        clockReference.map { .init(epoch: clockEpoch, wall: $0.wall, monotonic: $0.mono) }
    }
    private var prefix: (points: [ResourceHistoryPoint], data: Data)?
    private static let header: [UInt8] = [0x52, 0x48, 0x4d, 0x02]
    private func encodeShard(_ points: [ResourceHistoryPoint]) throws -> Data {
        let encoder = JSONEncoder()
        var data = Data(#"{"version":1,"points":["#.utf8)
        var start = 0
        if let prefix, points.starts(with: prefix.points) {
            data = prefix.data
            start = prefix.points.count
        }
        for i in start..<points.count {
            if i == points.count - 1 { prefix = (Array(points[..<i]), data) }
            if i > 0 { data.append(contentsOf: ",".utf8) }
            data.append(try encoder.encode(points[i]))
        }
        data.append(contentsOf: #"],"clockState":"#.utf8)
        data.append(try encoder.encode(currentClockState))
        data.append(contentsOf: "}".utf8)
        guard data.count <= 1024 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
        guard data.count >= 2048 else { return data }
        var packed = Data(Self.header)
        withUnsafeBytes(of: UInt32(data.count).littleEndian) { packed.append(contentsOf: $0) }
        var buffer = [UInt8](repeating: 0, count: data.count)
        let count = data.withUnsafeBytes { bytes in
            compression_encode_buffer(
                &buffer, bytes.count, bytes.bindMemory(to: UInt8.self).baseAddress!,
                bytes.count, nil, COMPRESSION_LZ4)
        }
        guard count > 0, count + packed.count < data.count else { return data }
        packed.append(contentsOf: buffer.prefix(count))
        return packed
    }
    private func decodeShard(at file: URL) throws -> Shard {
        let data = try Data(contentsOf: file)
        guard data.starts(with: Self.header) else { return try JSONDecoder().decode(Shard.self, from: data) }
        guard data.count > 8 else { throw CocoaError(.fileReadCorruptFile) }
        let count = Int(
            UInt32(littleEndian: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }))
        guard (1...1024 * 1024).contains(count) else { throw CocoaError(.fileReadCorruptFile) }
        var decoded = [UInt8](repeating: 0, count: count + 1)
        let actual = data.withUnsafeBytes { bytes in
            compression_decode_buffer(
                &decoded, count + 1, bytes.bindMemory(to: UInt8.self).baseAddress! + 8,
                bytes.count - 8, nil, COMPRESSION_LZ4)
        }
        guard actual == count else { throw CocoaError(.fileReadCorruptFile) }
        return try JSONDecoder().decode(Shard.self, from: Data(decoded.prefix(count)))
    }
    private func regularSize(_ path: URL) throws -> Int {
        var info = stat()
        guard path.path.withCString({ lstat($0, &info) }) == 0,
            (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0, info.st_size <= Int.max
        else { throw CocoaError(.fileReadCorruptFile) }
        return Int(info.st_size)
    }
    private func hour(_ path: URL) -> Int64? {
        guard path.pathExtension == "relaymetric", let h = Int64(path.deletingPathExtension().lastPathComponent),
            h >= 0, h <= 32_503_680_000 / 3600, String(h) == path.deletingPathExtension().lastPathComponent
        else { return nil }
        return h
    }
    private func removeShard(_ path: URL) throws {
        try verifyAncestors()
        guard hour(path) != nil else { throw CocoaError(.fileWriteNoPermission) }
        _ = try regularSize(path)
        try FileManager.default.removeItem(at: path)
    }
    private func url(_ hour: Int64) -> URL { root.appendingPathComponent("\(hour).relaymetric") }
    private func read(_ hour: Int64) throws -> [ResourceHistoryPoint] {
        let path = url(hour)
        guard let stamp = try ReceivedFileMetadata.read(path) else { return [] }
        if let cached, cached.hour == hour, cached.stamp == stamp { return cached.points }
        guard stamp.size <= 1024 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
        var shard = try decodeShard(at: path)
        guard shard.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
        for index in shard.points.indices {
            if var memory = shard.points[index].metrics[.memory], let peak = memory.maximum, peak > 0, peak.isSubnormal
            {
                memory.maximum = Double(peak.bitPattern)
                memory.weightedSum /= Double.leastNonzeroMagnitude
                shard.points[index].metrics[.memory] = memory
            }
            let point = shard.points[index]
            guard point.segment.count <= 256, (point.measurementIdentity?.count ?? 0) <= 256, point.end > point.start,
                point.end.timeIntervalSince(point.start) <= 3600
            else { throw CocoaError(.fileReadCorruptFile) }
            for v in point.metrics.values {
                guard v.weightedSum.isFinite, v.weightedSum >= 0, v.weightedSum <= 1e36,
                    v.weight.isFinite, v.weight >= 0, v.weight <= 1e7, (1...10_000_000).contains(v.sampleCount),
                    v.coverageSeconds.isFinite, v.coverageSeconds >= 0, v.coverageSeconds <= 1e7,
                    v.maximum.map({ $0.isFinite && $0 >= 0 && $0 <= 1e30 }) == true
                else { throw CocoaError(.fileReadCorruptFile) }
            }
        }
        cached = (hour, stamp, shard.points)
        return shard.points
    }
    private var damaged: URL { root.appendingPathComponent("damaged.relaymetric") }
    private func readOrSetAside(_ hour: Int64) throws -> [ResourceHistoryPoint] {
        do { return try read(hour) } catch
            where error is DecodingError || (error as? CocoaError)?.code == .fileReadCorruptFile
        {
            try verifyAncestors()
            if FileManager.default.fileExists(atPath: damaged.path) { try FileManager.default.removeItem(at: damaged) }
            try FileManager.default.moveItem(at: url(hour), to: damaged)
            return []
        }
    }
    func append(
        _ sample: ResourceMonitorSnapshot, monotonic: Double, options: ResourceMonitorOptions,
        runGeneration incoming: UInt64 = 0
    ) {
        guard options.recordEnabled, monotonic.isFinite, monotonic >= 0 else { return }
        let wall = sample.sampledAt.timeIntervalSince1970
        guard wall.isFinite, wall >= 0, wall <= 32_503_680_000 else { return }
        do {
            guard incoming >= runGeneration, finishedGeneration.map({ incoming > $0 }) ?? true else { return }
            if incoming != runGeneration {
                last = nil
                runGeneration = incoming
            }
            if !initialized { try prepare() }
            let scope =
                ["relay-main-process", "relay-main+verified-bundled-helpers"].contains(sample.scope)
                ? "relay-whole-app" : sample.scope
            let basis = "relay-app-metrics-v2:cpu-core100:memory-bytes:gpu-percent:cpu-power-watts:rusage-v6:" + scope
            let old = last
            let sameProcess = old?.scope == sample.scope + ":" + sample.seriesIdentity
            let clockChanged =
                old.map {
                    sameProcess && monotonic > $0.mono
                        && (wall < $0.wall
                            || (monotonic - $0.mono <= Double(options.intervalSeconds * 3)
                                && abs((wall - $0.wall) - (monotonic - $0.mono)) > 5))
                } ?? false
            if clockChanged { clockEpoch = UUID().uuidString }
            if measurementBasis != basis || clockChanged {
                measurementIdentity = SHA256.hash(data: Data((basis + ":" + clockEpoch).utf8)).map {
                    String(format: "%02x", $0)
                }.joined()
                measurementBasis = basis
            }
            clockReference = (wall, monotonic)
            let contiguous =
                old.map {
                    monotonic > $0.mono && monotonic - $0.mono <= Double(options.intervalSeconds * 3)
                        && abs((wall - $0.wall) - (monotonic - $0.mono)) <= 5
                        && $0.scope == sample.scope + ":" + sample.seriesIdentity
                } ?? false
            if !contiguous { segment = sample.scope + ":" + build + ":" + UUID().uuidString }
            let seconds = contiguous ? monotonic - old!.mono : 0
            last = (wall, monotonic, sample.scope + ":" + sample.seriesIdentity)
            let hour = Int64(floor(wall / 3600))
            let minute = floor(wall / 60) * 60
            var points = try dirty.removeValue(forKey: hour) ?? readOrSetAside(hour)
            let index =
                points.last.map { $0.start.timeIntervalSince1970 == minute && $0.segment == segment } == true
                ? points.indices.last : nil
            var point =
                index.map { points[$0] }
                ?? ResourceHistoryPoint(
                    start: Date(timeIntervalSince1970: minute), end: Date(timeIntervalSince1970: minute + 60),
                    segment: segment, metrics: [:], measurementIdentity: measurementIdentity)
            let values: [ResourceMetric: Double?] = [
                .cpu: contiguous ? sample.cpuPercent : nil, .memory: sample.memoryBytes.map { Double($0) },
                .gpu: sample.gpuPercent, .cpuPower: contiguous ? sample.cpuPowerWatts : nil,
                .diskRead: contiguous ? sample.diskReadBytesPerSecond : nil,
                .diskWrite: contiguous ? sample.diskWriteBytesPerSecond : nil,
            ]
            for (metric, value) in values {
                if let value {
                    var v = point.metrics[metric] ?? .init()
                    v.add(value, seconds: seconds)
                    point.metrics[metric] = v
                }
            }
            if let index { points[index] = point } else { points.append(point) }
            dirty[hour] = points
            if monotonic - lastFlush >= 60 {
                flush(now: sample.sampledAt, options: options)
                lastFlush = monotonic
            }
        } catch {
            unavailableReason = "history_unavailable"
            dirty.removeAll()
            last = nil
        }
    }
    func finishSegment(now: Date, options: ResourceMonitorOptions, runGeneration incoming: UInt64) {
        guard incoming >= runGeneration else { return }
        runGeneration = incoming
        finishedGeneration = incoming
        if !dirty.isEmpty { flush(now: now, options: options) }
        last = nil
    }
    private struct Inventory {
        var bytes = 0
        var sizes: [Int64: Int] = [:]
        mutating func replace(_ hour: Int64, with size: Int?) {
            bytes += (size ?? 0) - (sizes[hour] ?? 0)
            sizes[hour] = size
        }
    }
    private func inventory() throws -> Inventory {
        try verifyAncestors()
        var index = Inventory()
        if !FileManager.default.fileExists(atPath: root.path) { return index }
        for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            let size = try regularSize(file)
            let (total, overflow) = index.bytes.addingReportingOverflow(size)
            guard !overflow else { throw CocoaError(.fileWriteOutOfSpace) }
            index.bytes = total
            if let h = hour(file) { index.sizes[h] = size }
        }
        return index
    }
    func storageBytes() -> Int {
        do { return try inventory().bytes } catch {
            unavailableReason = "history_unavailable"
            return Int.max
        }
    }
    func flush(now: Date, options: ResourceMonitorOptions) {
        guard !dirty.isEmpty || initialized || FileManager.default.fileExists(atPath: root.path) else { return }
        do {
            try prepare()
            var index = try inventory()
            if clockEpoch != persistedClockEpoch, let newestDirty = dirty.keys.max(),
                let anchor = clockAnchorHour, anchor > newestDirty,
                FileManager.default.fileExists(atPath: url(anchor).path)
            {
                dirty[anchor] = try read(anchor)
            }
            let highestWritten = dirty.keys.max()
            for hour in dirty.keys.sorted(by: >) {
                let points = dirty[hour]!
                let data = try encodeShard(points)
                guard data.count <= options.maximumBytes else { throw CocoaError(.fileWriteOutOfSpace) }
                try verifyAncestors()
                if FileManager.default.fileExists(atPath: url(hour).path) { _ = try regularSize(url(hour)) }
                try data.write(to: url(hour), options: .atomic)
                if let stamp = try ReceivedFileMetadata.read(url(hour)) { cached = (hour, stamp, points) }
                index.replace(hour, with: data.count)
            }
            if let highestWritten {
                let previous = clockAnchorHour.flatMap {
                    FileManager.default.fileExists(atPath: url($0).path) ? $0 : nil
                }
                clockAnchorHour = max(previous ?? highestWritten, highestWritten)
                persistedClockEpoch = clockEpoch
            }
            dirty.removeAll()
            unavailableReason = try prune(&index, now: now, options: options) ? nil : "history_unavailable"
        } catch {
            unavailableReason = "history_unavailable"
            dirty.removeAll()
        }
    }
    private static func series(_ point: ResourceHistoryPoint) -> String {
        guard let identity = point.measurementIdentity, let end = point.segment.lastIndex(of: ":") else {
            return point.segment
        }
        return identity + ":" + point.segment[..<end]
    }
    private func prune(_ index: inout Inventory, now: Date, options: ResourceMonitorOptions) throws -> Bool {
        var complete = true
        let hours = index.sizes.keys.sorted()
        let cutoff = now.timeIntervalSince1970 - Double(options.retentionDays) * 86400
        for hour in hours {
            let file = url(hour)
            if Double(hour + 1) * 3600 <= cutoff {
                try removeShard(file)
                index.replace(hour, with: nil)
                continue
            }
            if Double(hour + 1) * 3600 < now.timeIntervalSince1970 - 2 * 86400, !rolledHours.contains(hour) {
                let points: [ResourceHistoryPoint]
                do { points = try read(hour) } catch {
                    complete = false
                    continue
                }
                let groups = Dictionary(grouping: points, by: Self.series)
                if points.count > groups.count {
                    let rolled = groups.values.map { rows -> ResourceHistoryPoint in
                        var metrics: [ResourceMetric: ResourceMetricSummary] = [:]
                        for row in rows {
                            for (m, v) in row.metrics {
                                var a = metrics[m] ?? .init()
                                a.merge(v)
                                metrics[m] = a
                            }
                        }
                        return .init(
                            start: Date(timeIntervalSince1970: Double(hour) * 3600),
                            end: Date(timeIntervalSince1970: Double(hour + 1) * 3600), segment: rows[0].segment,
                            metrics: metrics, measurementIdentity: rows[0].measurementIdentity)
                    }
                    let data = try encodeShard(rolled)
                    index.replace(hour, with: data.count)
                    try data.write(to: file, options: .atomic)
                }
                rolledHours.insert(hour)
            }
        }
        for hour in hours {
            if index.bytes <= options.maximumBytes { break }
            if index.sizes[hour] != nil {
                try removeShard(url(hour))
                index.replace(hour, with: nil)
            }
        }
        guard index.bytes <= options.maximumBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        return complete
    }
    func comparison(period: ResourcePeriod, now: Date, options: ResourceMonitorOptions) -> ResourceHistoryComparison {
        var all: [ResourceHistoryPoint] = []
        do {
            try prepare()
            var index = try inventory()
            unavailableReason = try prune(&index, now: now, options: options) ? nil : "history_unavailable"
            let earliest = max(
                now.timeIntervalSince1970 - period.seconds * 2,
                now.timeIntervalSince1970 - Double(options.retentionDays) * 86400)
            for hour in index.sizes.keys.sorted() where Double(hour + 1) * 3600 > earliest {
                do { all += try dirty[hour] ?? read(hour) } catch { unavailableReason = "history_unavailable" }
            }
            for (hour, points) in dirty where !FileManager.default.fileExists(atPath: url(hour).path) { all += points }
        } catch { unavailableReason = "history_unavailable" }
        let comparisonStart = now.addingTimeInterval(-period.seconds * 2)
        let retentionStart = now.addingTimeInterval(-Double(options.retentionDays) * 86400)
        var metricSegments: [ResourceMetric: Set<String>] = [:]
        for row in all where row.start >= comparisonStart && row.start >= retentionStart && row.start < now {
            for metric in row.metrics.keys {
                metricSegments[metric, default: []].insert(row.measurementIdentity ?? "legacy:" + row.segment)
            }
        }
        let mixedMetrics = Set(metricSegments.filter { $0.value.count > 1 }.map(\.key))
        func window(_ start: Date, _ end: Date) -> ResourceHistoryWindow {
            let cutoff = now.addingTimeInterval(-Double(options.retentionDays) * 86400)
            let rows = all.filter { $0.start >= start && $0.start >= cutoff && $0.start < end }.sorted {
                $0.start < $1.start
            }
            var summaries: [ResourceMetric: ResourceMetricSummary] = [:]
            var bins: [String: ResourceHistoryPoint] = [:]
            let width = max(60, ceil(end.timeIntervalSince(start) / 720 / 60) * 60)
            for row in rows {
                for (m, v) in row.metrics where !mixedMetrics.contains(m) {
                    var a = summaries[m] ?? .init()
                    a.merge(v)
                    summaries[m] = a
                }
                let t = floor(row.start.timeIntervalSince(start) / width) * width + start.timeIntervalSince1970
                let key = "\(t):\(row.segment)"
                var p =
                    bins[key]
                    ?? .init(
                        start: Date(timeIntervalSince1970: t),
                        end: Date(timeIntervalSince1970: min(t + width, end.timeIntervalSince1970)),
                        segment: row.segment, metrics: [:], measurementIdentity: row.measurementIdentity)
                p.end = max(p.end, min(row.end, end))
                for (m, v) in row.metrics {
                    var a = p.metrics[m] ?? .init()
                    a.merge(v)
                    p.metrics[m] = a
                }
                bins[key] = p
            }
            let ordered = bins.values.sorted { $0.start < $1.start }
            let points = ordered.count <= 720 ? ordered : (0..<720).map { ordered[$0 * (ordered.count - 1) / 719] }
            return .init(
                start: start, end: end, points: points, metrics: summaries,
                summaryUnavailableReason: mixedMetrics.isEmpty ? nil : "mixed_measurement_segments")
        }
        let start = now.addingTimeInterval(-period.seconds)
        return .init(
            current: window(start, now), previous: window(start.addingTimeInterval(-period.seconds), start),
            unavailableReason: unavailableReason)
    }
    func clear() {
        do {
            try verifyAncestors()
            if FileManager.default.fileExists(atPath: root.path) {
                for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                where hour(file) != nil && (try? regularSize(file)) != nil { try removeShard(file) }
                if FileManager.default.fileExists(atPath: damaged.path) {
                    try FileManager.default.removeItem(at: damaged)
                }
            }
            dirty.removeAll()
            cached = nil
            prefix = nil
            last = nil
            initialized = false
            clockReference = nil
            clockAnchorHour = nil
            clockEpoch = UUID().uuidString
            persistedClockEpoch = clockEpoch
            measurementBasis = nil
            rolledHours = []
            unavailableReason = nil
        } catch { unavailableReason = "history_clear_failed" }
    }
}
