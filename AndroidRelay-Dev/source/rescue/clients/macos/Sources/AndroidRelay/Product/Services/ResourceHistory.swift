import Foundation
import Darwin
import CryptoKit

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
    if ![1,2,5,10,30].contains(v.intervalSeconds) { v.intervalSeconds = 2 }
    if ![7,30,90].contains(v.retentionDays) { v.retentionDays = 90 }
    if ![16,32,64].map({ $0 * 1024 * 1024 }).contains(v.maximumBytes) { v.maximumBytes = 32 * 1024 * 1024 }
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
    weightedSum += value * w; weight += w; sampleCount += 1
    maximum = max(maximum ?? value, value); coverageSeconds += seconds
  }
  mutating func merge(_ v: Self) {
    weightedSum += v.weightedSum; weight += v.weight; sampleCount += v.sampleCount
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
struct ResourceHistoryComparison: Sendable { let current: ResourceHistoryWindow, previous: ResourceHistoryWindow; var unavailableReason: String? = nil }

actor ResourceHistoryStore {
  private struct ClockState: Codable { var epoch: String; var wall: Double; var monotonic: Double }
  private struct Shard: Codable { var version = 1; var points: [ResourceHistoryPoint]; var clockState: ClockState? = nil }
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
  private var ring: [ResourceMonitorSnapshot] = []
  private var initialized = false
  private var rolledHours = Set<Int64>()
  private(set) var unavailableReason: String?
  private(set) var filesystemPasses = 0
  init(root: URL, build: String = "test") { self.root = root; self.build = build }
  private func verifyAncestors() throws {
    filesystemPasses += 1
    var path = ""
    for component in root.path.split(separator: "/") {
      path += "/" + component
      var info = stat()
      let result = path.withCString { lstat($0, &info) }
      if result != 0 { guard errno == ENOENT else { throw CocoaError(.fileReadNoPermission) }; continue }
      if (info.st_mode & S_IFMT) == S_IFLNK {
        let expected = ["/var": "/private/var", "/tmp": "/private/tmp", "/etc": "/private/etc"][path]
        let target = try FileManager.default.destinationOfSymbolicLink(atPath: path)
        guard let expected, target == expected || target == String(expected.dropFirst()) else { throw CocoaError(.fileWriteNoPermission) }
      } else { guard (info.st_mode & S_IFMT) == S_IFDIR else { throw CocoaError(.fileWriteNoPermission) } }
    }
  }
  private func prepare() throws {
    try verifyAncestors()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try verifyAncestors()
    if !initialized {
      if let latest = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter({ hour($0) != nil }).max(by: { hour($0)! < hour($1)! }) {
        clockAnchorHour = hour(latest)
        guard try regularSize(latest) <= 1024 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
        if let clock = try JSONDecoder().decode(Shard.self, from: Data(contentsOf: latest)).clockState {
          guard !clock.epoch.isEmpty, clock.epoch.count <= 64, clock.wall.isFinite, clock.wall >= 0,
            clock.wall <= 32503680000, clock.monotonic.isFinite, clock.monotonic >= 0 else { throw CocoaError(.fileReadCorruptFile) }
          clockEpoch = clock.epoch; persistedClockEpoch = clock.epoch; clockReference = (clock.wall, clock.monotonic)
        }
      }
      initialized = true
    }
  }
  private var currentClockState: ClockState? {
    clockReference.map { .init(epoch: clockEpoch, wall: $0.wall, monotonic: $0.mono) }
  }
  private func regularSize(_ path: URL) throws -> Int {
    var info = stat()
    guard path.path.withCString({ lstat($0, &info) }) == 0,
      (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0, info.st_size <= Int.max else { throw CocoaError(.fileReadCorruptFile) }
    return Int(info.st_size)
  }
  private func hour(_ path: URL) -> Int64? {
    guard path.pathExtension == "relaymetric", let h = Int64(path.deletingPathExtension().lastPathComponent),
      h >= 0, h <= 32503680000 / 3600, String(h) == path.deletingPathExtension().lastPathComponent else { return nil }
    return h
  }
  private func removeShard(_ path: URL) throws {
    try verifyAncestors(); guard hour(path) != nil else { throw CocoaError(.fileWriteNoPermission) }
    _ = try regularSize(path); try FileManager.default.removeItem(at: path)
  }
  private func url(_ hour: Int64) -> URL { root.appendingPathComponent("\(hour).relaymetric") }
  private func read(_ hour: Int64) throws -> [ResourceHistoryPoint] {
    let path = url(hour)
    guard FileManager.default.fileExists(atPath: path.path) else { return [] }
    guard try regularSize(path) <= 1024 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
    var shard = try JSONDecoder().decode(Shard.self, from: Data(contentsOf: path))
    guard shard.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
    for index in shard.points.indices {
      if var memory = shard.points[index].metrics[.memory], let peak = memory.maximum, peak > 0, peak.isSubnormal {
        memory.maximum = Double(peak.bitPattern)
        memory.weightedSum /= Double.leastNonzeroMagnitude
        shard.points[index].metrics[.memory] = memory
      }
      let point = shard.points[index]
      guard point.segment.count <= 256, (point.measurementIdentity?.count ?? 0) <= 256, point.end > point.start, point.end.timeIntervalSince(point.start) <= 3600 else { throw CocoaError(.fileReadCorruptFile) }
      for v in point.metrics.values {
        guard v.weightedSum.isFinite, v.weightedSum >= 0, v.weightedSum <= 1e36,
          v.weight.isFinite, v.weight >= 0, v.weight <= 1e7, (1...10_000_000).contains(v.sampleCount),
          v.coverageSeconds.isFinite, v.coverageSeconds >= 0, v.coverageSeconds <= 1e7,
          v.maximum.map({ $0.isFinite && $0 >= 0 && $0 <= 1e30 }) == true else { throw CocoaError(.fileReadCorruptFile) }
      }
    }
    return shard.points
  }
  func append(_ sample: ResourceMonitorSnapshot, monotonic: Double, options: ResourceMonitorOptions, runGeneration incoming: UInt64 = 0) {
    guard options.recordEnabled, monotonic.isFinite, monotonic >= 0 else { return }
    let wall = sample.sampledAt.timeIntervalSince1970
    guard wall.isFinite, wall >= 0, wall <= 32503680000 else { return }
    do {
      guard incoming >= runGeneration, finishedGeneration.map({ incoming > $0 }) ?? true else { return }
      if incoming != runGeneration { last = nil; runGeneration = incoming }
      if !initialized { try prepare() }
      let scope = ["relay-main-process", "relay-main+verified-bundled-helpers"].contains(sample.scope) ? "relay-whole-app" : sample.scope
      let basis = "relay-app-metrics-v1:cpu-core100:memory-bytes:gpu-percent:cpu-power-watts:rusage-v6:" + scope
      let old = last
      let sameProcess = old?.scope == sample.scope + ":" + sample.seriesIdentity
      let clockChanged = old.map {
        sameProcess && monotonic > $0.mono && (wall < $0.wall ||
          (monotonic - $0.mono <= Double(options.intervalSeconds * 3)
            && abs((wall - $0.wall) - (monotonic - $0.mono)) > 5))
      } ?? false
      if clockChanged { clockEpoch = UUID().uuidString }
      if measurementBasis != basis || clockChanged {
        measurementIdentity = SHA256.hash(data: Data((basis + ":" + clockEpoch).utf8)).map { String(format: "%02x", $0) }.joined()
        measurementBasis = basis
      }
      clockReference = (wall, monotonic)
      let contiguous = old.map { monotonic > $0.mono && monotonic - $0.mono <= Double(options.intervalSeconds * 3)
        && abs((wall - $0.wall) - (monotonic - $0.mono)) <= 5 && $0.scope == sample.scope + ":" + sample.seriesIdentity } ?? false
      if !contiguous { segment = sample.scope + ":" + build + ":" + UUID().uuidString }
      let seconds = contiguous ? monotonic - old!.mono : 0
      last = (wall, monotonic, sample.scope + ":" + sample.seriesIdentity)
      ring.append(sample); if ring.count > 120 { ring.removeFirst(ring.count - 120) }
      let hour = Int64(floor(wall / 3600)), minute = floor(wall / 60) * 60
      var points = try dirty[hour] ?? read(hour)
      let index = points.last.map { $0.start.timeIntervalSince1970 == minute && $0.segment == segment } == true
        ? points.indices.last : nil
      var point = index.map { points[$0] } ?? ResourceHistoryPoint(start: Date(timeIntervalSince1970: minute), end: Date(timeIntervalSince1970: minute + 60), segment: segment, metrics: [:], measurementIdentity: measurementIdentity)
      let values: [ResourceMetric: Double?] = [.cpu: contiguous ? sample.cpuPercent : nil, .memory: sample.memoryBytes.map { Double($0) }, .gpu: sample.gpuPercent, .cpuPower: contiguous ? sample.cpuPowerWatts : nil,
        .diskRead: contiguous ? sample.diskReadBytesPerSecond : nil, .diskWrite: contiguous ? sample.diskWriteBytesPerSecond : nil]
      for (metric, value) in values { if let value { var v = point.metrics[metric] ?? .init(); v.add(value, seconds: seconds); point.metrics[metric] = v } }
      if let index { points[index] = point } else { points.append(point) }
      dirty[hour] = points
      if monotonic - lastFlush >= 60 { flush(now: sample.sampledAt, options: options); lastFlush = monotonic }
    } catch { unavailableReason = "history_unavailable"; dirty.removeAll(); last = nil }
  }
  func finishSegment(now: Date, options: ResourceMonitorOptions, runGeneration incoming: UInt64) {
    guard incoming >= runGeneration else { return }
    runGeneration = incoming; finishedGeneration = incoming
    if !dirty.isEmpty { flush(now: now, options: options) }
    last = nil
  }
  private func files() throws -> [URL] {
    try verifyAncestors()
    return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
      .filter { hour($0) != nil && (try? regularSize($0)) != nil }.sorted { hour($0)! < hour($1)! }
  }
  private func measuredStorageBytes() throws -> Int {
    try verifyAncestors()
    if !FileManager.default.fileExists(atPath: root.path) { return 0 }
    var bytes = 0
    for entry in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
      let (total, overflow) = bytes.addingReportingOverflow(try regularSize(entry))
      guard !overflow else { throw CocoaError(.fileWriteOutOfSpace) }; bytes = total
    }
    return bytes
  }
  func storageBytes() -> Int {
    do { return try measuredStorageBytes() }
    catch { unavailableReason = "history_unavailable"; return Int.max }
  }
  func flush(now: Date, options: ResourceMonitorOptions) {
    guard !dirty.isEmpty || initialized || FileManager.default.fileExists(atPath: root.path) else { return }
    do {
      try prepare()
      _ = try measuredStorageBytes()
      if clockEpoch != persistedClockEpoch, let newestDirty = dirty.keys.max(),
         let anchor = clockAnchorHour, anchor > newestDirty,
         FileManager.default.fileExists(atPath: url(anchor).path) {
        dirty[anchor] = try read(anchor)
      }
      let highestWritten = dirty.keys.max()
      for hour in dirty.keys.sorted(by: >) {
        let points = dirty[hour]!
        let data = try JSONEncoder().encode(Shard(points: points, clockState: currentClockState))
        guard data.count <= 1024 * 1024, data.count <= options.maximumBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        try verifyAncestors()
        if FileManager.default.fileExists(atPath: url(hour).path) { _ = try regularSize(url(hour)) }
        try data.write(to: url(hour), options: .atomic)
      }
      if let highestWritten {
        let previous = clockAnchorHour.flatMap { FileManager.default.fileExists(atPath: url($0).path) ? $0 : nil }
        clockAnchorHour = max(previous ?? highestWritten, highestWritten)
        persistedClockEpoch = clockEpoch
      }
      dirty.removeAll()
      unavailableReason = try prune(now: now, options: options) ? nil : "history_unavailable"
    } catch { unavailableReason = "history_unavailable"; dirty.removeAll() }
  }
  private func prune(now: Date, options: ResourceMonitorOptions) throws -> Bool {
    var complete = true
    var bytes = try measuredStorageBytes()
    let entries = try files()
    let cutoff = now.timeIntervalSince1970 - Double(options.retentionDays) * 86400
    for file in entries {
      guard let hour = Int64(file.deletingPathExtension().lastPathComponent) else { continue }
      if Double(hour + 1) * 3600 <= cutoff {
        bytes -= try regularSize(file); try removeShard(file); continue
      }
      if Double(hour + 1) * 3600 < now.timeIntervalSince1970 - 2 * 86400, !rolledHours.contains(hour) {
        let points: [ResourceHistoryPoint]
        do { points = try read(hour) }
        catch { complete = false; continue }
        let groups = Dictionary(grouping: points, by: \.segment)
        if points.count > groups.count {
          let rolled = groups.map { key, rows -> ResourceHistoryPoint in
            var metrics: [ResourceMetric: ResourceMetricSummary] = [:]
            for row in rows { for (m, v) in row.metrics { var a = metrics[m] ?? .init(); a.merge(v); metrics[m] = a } }
            return .init(start: Date(timeIntervalSince1970: Double(hour) * 3600), end: Date(timeIntervalSince1970: Double(hour + 1) * 3600), segment: key, metrics: metrics, measurementIdentity: rows.first?.measurementIdentity)
          }
          let data = try JSONEncoder().encode(Shard(points: rolled, clockState: currentClockState))
          bytes += data.count - (try regularSize(file))
          try data.write(to: file, options: .atomic)
        }
        rolledHours.insert(hour)
      }
    }
    for file in entries where bytes > options.maximumBytes && Double(hour(file)! + 1) * 3600 > cutoff {
      let size = try regularSize(file)
      try removeShard(file); bytes -= size
    }
    guard bytes <= options.maximumBytes else { throw CocoaError(.fileWriteOutOfSpace) }
    return complete
  }
  func comparison(period: ResourcePeriod, now: Date, options: ResourceMonitorOptions) -> ResourceHistoryComparison {
    var all: [ResourceHistoryPoint] = []
    do {
      try prepare()
      unavailableReason = try prune(now: now, options: options) ? nil : "history_unavailable"
      let earliest = max(now.timeIntervalSince1970 - period.seconds * 2, now.timeIntervalSince1970 - Double(options.retentionDays) * 86400)
      for file in try files() {
        guard let hour = Int64(file.deletingPathExtension().lastPathComponent), Double(hour + 1) * 3600 > earliest else { continue }
        do { all += try dirty[hour] ?? read(hour) }
        catch { unavailableReason = "history_unavailable" }
      }
      for (hour, points) in dirty where !FileManager.default.fileExists(atPath: url(hour).path) { all += points }
    } catch { unavailableReason = "history_unavailable" }
    let comparisonStart = now.addingTimeInterval(-period.seconds * 2)
    let retentionStart = now.addingTimeInterval(-Double(options.retentionDays) * 86400)
    var metricSegments: [ResourceMetric: Set<String>] = [:]
    for row in all where row.start >= comparisonStart && row.start >= retentionStart && row.end <= now {
      for metric in row.metrics.keys { metricSegments[metric, default: []].insert(row.measurementIdentity ?? "legacy:" + row.segment) }
    }
    let mixedMetrics = Set(metricSegments.filter { $0.value.count > 1 }.map(\.key))
    func window(_ start: Date, _ end: Date) -> ResourceHistoryWindow {
      let cutoff = now.addingTimeInterval(-Double(options.retentionDays) * 86400)
      let rows = all.filter { $0.start >= start && $0.start >= cutoff && $0.end <= end }.sorted { $0.start < $1.start }
      var summaries: [ResourceMetric: ResourceMetricSummary] = [:]
      var bins: [String: ResourceHistoryPoint] = [:]
      let width = max(60, ceil(end.timeIntervalSince(start) / 720 / 60) * 60)
      for row in rows {
        for (m,v) in row.metrics where !mixedMetrics.contains(m) { var a = summaries[m] ?? .init(); a.merge(v); summaries[m] = a }
        let t = floor(row.start.timeIntervalSince(start) / width) * width + start.timeIntervalSince1970
        let key = "\(t):\(row.segment)"
        var p = bins[key] ?? .init(start: Date(timeIntervalSince1970: t), end: Date(timeIntervalSince1970: min(t + width, end.timeIntervalSince1970)), segment: row.segment, metrics: [:], measurementIdentity: row.measurementIdentity)
        for (m,v) in row.metrics { var a = p.metrics[m] ?? .init(); a.merge(v); p.metrics[m] = a }; bins[key] = p
      }
      return .init(start: start, end: end, points: Array(bins.values.sorted { $0.start < $1.start }.suffix(720)), metrics: summaries, summaryUnavailableReason: mixedMetrics.isEmpty ? nil : "mixed_measurement_segments")
    }
    let start = now.addingTimeInterval(-period.seconds)
    return .init(current: window(start, now), previous: window(start.addingTimeInterval(-period.seconds), start), unavailableReason: unavailableReason)
  }
  func clear() {
    do {
      try verifyAncestors()
      if FileManager.default.fileExists(atPath: root.path) { for file in try files() { try removeShard(file) } }
      dirty.removeAll(); ring.removeAll(); last = nil; initialized = false
      clockReference = nil; clockAnchorHour = nil; clockEpoch = UUID().uuidString
      persistedClockEpoch = clockEpoch; measurementBasis = nil; rolledHours = []
      unavailableReason = nil
    }
    catch { unavailableReason = "history_unavailable" }
  }
}
