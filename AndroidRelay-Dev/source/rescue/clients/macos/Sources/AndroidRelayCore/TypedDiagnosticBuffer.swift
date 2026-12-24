import Foundation

public struct TypedDiagnosticBuffer: Sendable {
    private var values: [V2Diagnostic] = []
    private var transitions: [V2BluetoothTransition] = []
    private var touched: [String: TimeInterval] = [:]
    private var failures: [V2DiagnosticCategory: TimeInterval] = [:]
    private var transitionTime: TimeInterval = 0
    private func key(_ value: V2Diagnostic) -> String {
        "\(value.category.rawValue).\(value.event.rawValue).\(value.code).\(value.lane)"
    }
    public init() {}
    public mutating func record(_ value: V2Diagnostic, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard (try? value.validate()) != nil else { return }
        expire(at: now)
        if value.event == .failure {
            let occurrence = now - Double(value.lastFailureAgeSeconds)
            failures[value.category] = max(failures[value.category] ?? occurrence, occurrence)
        }
        if let index = values.firstIndex(where: {
            $0.category == value.category && $0.event == value.event && $0.code == value.code && $0.lane == value.lane
        }) {
            let old = values[index]
            values[index] = try! V2Diagnostic(
                category: value.category, event: value.event, code: value.code,
                count: min(2_147_483_647, old.count + value.count), lane: value.lane,
                byteCount: value.byteCount, lastFailureAgeSeconds: value.lastFailureAgeSeconds)
        } else if values.count < 117 {
            values.append(value)
        } else {
            let counter = try! V2Diagnostic(
                category: value.category, event: .counter, code: 0,
                count: value.count, lane: -1, byteCount: 0, lastFailureAgeSeconds: 0)
            if let index = values.firstIndex(where: {
                $0.category == counter.category && $0.event == .counter && $0.code == 0 && $0.lane == -1
            }) {
                let count = min(2_147_483_647, values[index].count + counter.count)
                values[index] = try! V2Diagnostic(
                    category: counter.category, event: .counter, code: 0,
                    count: count, lane: -1, byteCount: 0, lastFailureAgeSeconds: 0)
            } else {
                values.append(counter)
            }
            touched[key(counter)] = now
        }
        if values.contains(where: { key($0) == key(value) }) { touched[key(value)] = now }
    }
    public mutating func record(
        _ transition: V2BluetoothTransition, at now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        guard (try? transition.validate()) != nil else { return }
        expire(at: now)
        transitionTime = now
        transitions.append(transition)
        if transitions.count > 96 { transitions.removeFirst() }
    }
    private mutating func expire(at now: TimeInterval) {
        values = values.filter { now - (touched[key($0)] ?? now) < 604800 }
        let keys = Set(values.map(key))
        touched = touched.filter { keys.contains($0.key) }
        if now - transitionTime >= 604800 { transitions.removeAll() }
    }
    public mutating func restore(_ data: Data, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) throws {
        guard data.count <= 65_536 else { throw V2Error.size }
        let value = try V2JSON.decode(V2DiagnosticExport.self, from: data)
        for event in value.events { record(event, at: now) }
        for event in value.bluetooth ?? [] { record(event, at: now) }
    }
    public func export(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) throws -> Data {
        let events = try values.filter { now - (touched[key($0)] ?? now) < 604800 }.map { value in
            let age = failures[value.category].map { min(604800, max(0, now - $0)) } ?? 0
            return try V2Diagnostic(
                category: value.category, event: value.event, code: value.code,
                count: value.count, lane: value.lane, byteCount: value.byteCount,
                lastFailureAgeSeconds: Int64(age / 5) * 5)
        }
        let trace = now - transitionTime < 604800 ? transitions : []
        let data = try V2JSON.encode(
            V2DiagnosticExport(
                version: 2, events: events,
                bluetooth: trace.isEmpty ? nil : trace))
        guard data.count <= 65_536 else { throw V2Error.size }
        return data
    }
}

public enum DiagnosticRingInitiator: Int64, Sendable, CaseIterable {
    case system = 0
    case mac = 1
    case phone = 2
    case user = 3
    case network = 4
}

public struct DiagnosticRing: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        public let milliseconds: Int64
        public let code: Int64
        public let initiator: DiagnosticRingInitiator
    }
    public static let capacity = 512
    private static let timeRange: ClosedRange<Int64> = -(1 << 40)...(1 << 40)
    private static let codeRange: ClosedRange<Int64> = -2_147_483_648...2_147_483_647
    public private(set) var entries: [Entry] = []
    public private(set) var overwritten: Int64 = 0
    public init() {}

    public mutating func record(code: Int64, initiator: DiagnosticRingInitiator, at milliseconds: Int64) {
        guard Self.codeRange.contains(code), Self.timeRange.contains(milliseconds) else { return }
        let time = max(milliseconds, entries.last?.milliseconds ?? milliseconds)
        if entries.count == Self.capacity {
            entries.removeFirst()
            overwritten = min(2_147_483_647, overwritten + 1)
        }
        entries.append(Entry(milliseconds: time, code: code, initiator: initiator))
    }

    private struct File: Codable {
        let version: Int64
        let writtenAtMs: Int64
        let entries: [[Int64]]
        let overwritten: Int64?
        private enum CodingKeys: String, CodingKey { case version, writtenAtMs, entries, overwritten }
        private struct AnyKey: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }
        init(version: Int64, writtenAtMs: Int64, entries: [[Int64]], overwritten: Int64) {
            self.version = version
            self.writtenAtMs = writtenAtMs
            self.entries = entries
            self.overwritten = overwritten
        }
        init(from decoder: Decoder) throws {
            let keys = try decoder.container(keyedBy: AnyKey.self).allKeys.map(\.stringValue)
            guard Set(keys).isSubset(of: ["version", "writtenAtMs", "entries", "overwritten"]), keys.count >= 3 else {
                throw V2Error.invalid
            }
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decode(Int64.self, forKey: .version)
            writtenAtMs = try c.decode(Int64.self, forKey: .writtenAtMs)
            entries = try c.decode([[Int64]].self, forKey: .entries)
            overwritten = try c.decodeIfPresent(Int64.self, forKey: .overwritten)
        }
    }

    public func export(at milliseconds: Int64) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let written = max(milliseconds, entries.last?.milliseconds ?? milliseconds)
        var segment: Int64 = 0
        let rows = entries.enumerated().map { index, entry in
            if entry.code == 9_300_001 { segment += 1 }
            return [entry.milliseconds, entry.code, entry.initiator.rawValue, Int64(index + 1), segment]
        }
        let data = try encoder.encode(File(version: 1, writtenAtMs: written, entries: rows, overwritten: overwritten))
        guard data.count <= 65_536 else { throw V2Error.size }
        return data
    }

    public static func restore(_ data: Data, now milliseconds: Int64, age: TimeInterval) throws -> Self {
        guard data.count <= 65_536 else { throw V2Error.size }
        let file = try JSONDecoder().decode(File.self, from: data)
        guard file.version == 1, file.entries.count <= capacity, timeRange.contains(file.writtenAtMs),
            timeRange.contains(milliseconds)
        else { throw V2Error.invalid }
        let expected = file.writtenAtMs + Int64(max(0, min(age, 604_800)) * 1_000)
        let shift =
            file.writtenAtMs <= milliseconds && abs(expected - milliseconds) <= 120_000 ? 0 : milliseconds - expected
        var ring = Self()
        guard (0...2_147_483_647).contains(file.overwritten ?? 0) else { throw V2Error.invalid }
        ring.overwritten = file.overwritten ?? 0
        var segment: Int64 = 0
        for (index, value) in file.entries.enumerated() {
            guard value.count == (file.overwritten == nil ? 3 : 5), timeRange.contains(value[0]),
                value[0] <= file.writtenAtMs,
                codeRange.contains(value[1]), let initiator = DiagnosticRingInitiator(rawValue: value[2])
            else { throw V2Error.invalid }
            if value[1] == 9_300_001 { segment += 1 }
            if value.count == 5 {
                guard value[3] == Int64(index + 1), value[4] == segment else { throw V2Error.invalid }
            }
            guard milliseconds - (value[0] + shift) < 604_800_000 else { continue }
            ring.record(code: value[1], initiator: initiator, at: value[0] + shift)
        }
        return ring
    }
}
