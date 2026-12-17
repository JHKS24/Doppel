import AndroidRelayCore
import Foundation

struct HelperProbeFreshness: Sendable, Equatable {
    let kind: String
    let ageMs: Int64?
}

struct HelperProbeField: Sendable, Equatable {
    let status: String
    let value: HelperJSON
    let reason: String?
    let freshness: HelperProbeFreshness

    static func read(_ value: HelperJSON) -> Self {
        .init(status: "read", value: value, reason: nil, freshness: .init(kind: "current", ageMs: 0))
    }
    static func cached(_ value: HelperJSON, ageMs: Int64? = nil) -> Self {
        .init(status: "read", value: value, reason: nil, freshness: .init(kind: "cached", ageMs: ageMs))
    }
    static func unreadable(_ reason: String) -> Self {
        .init(status: "unreadable", value: .null, reason: reason, freshness: .init(kind: "unknown", ageMs: nil))
    }
}

struct HelperProbeSnapshot: Sendable {
    let fields: [String: HelperProbeField]
    let knownLiterals: [String: String]
    init(fields: [String: HelperProbeField], knownLiterals: [String: String] = [:]) {
        self.fields = fields
        self.knownLiterals = knownLiterals
    }
}

@MainActor protocol HelperProbeSource: AnyObject, Sendable {
    func collect(_ id: String, arguments: HelperJSON) async throws -> HelperProbeSnapshot
}

struct HelperProbeTarget: Hashable, Sendable {
    let device: String
    let installationID: String
}

struct HelperProbeObservation: Sendable {
    let observationID: String
    let probeID: String
    let target: HelperProbeTarget
    let scope: String
    let source: [String]
    let observedAtUtcMs: Int64
    let fields: [String: HelperProbeField]
    var ok: Bool { fields.values.contains { $0.status == "read" } }

    func json() -> HelperJSON {
        .object([
            "schemaVersion": .int(1), "observationID": .string(observationID), "probeID": .string(probeID),
            "target": .object(["device": .string(target.device), "installationID": .string(target.installationID)]),
            "scope": .string(scope), "source": .array(source.map(HelperJSON.string)),
            "observedAtUtcMs": .string(String(observedAtUtcMs)),
            "freshness": .object(
                fields.mapValues {
                    .object([
                        "kind": .string($0.freshness.kind), "ageMs": $0.freshness.ageMs.map(HelperJSON.int) ?? .null,
                    ])
                }),
            "fields": .object(
                fields.mapValues {
                    .object([
                        "status": .string($0.status), "value": $0.value,
                        "reason": $0.reason.map(HelperJSON.string) ?? .null,
                    ])
                }),
            "ok": .bool(ok),
        ])
    }
}

struct HelperProbeEvidence: Sendable {
    let observation: HelperProbeObservation
    let fieldName: String
    let value: HelperJSON
    let freshness: HelperProbeFreshness
}

final class HelperProbeEvidenceStore: @unchecked Sendable {
    private struct Key: Hashable {
        let probeID: String
        let target: HelperProbeTarget
        let scope: String
    }
    private var observations = [String: HelperProbeObservation]()
    private var newest = [Key: String]()
    private let lock = NSLock()
    private var closed = false

    func observation(_ id: String) -> HelperProbeObservation? { lock.withLock { observations[id] } }
    func latest(probeID: String, target: HelperProbeTarget, scope: String) -> HelperProbeObservation? {
        lock.withLock { newest[.init(probeID: probeID, target: target, scope: scope)].flatMap { observations[$0] } }
    }
    func field(observationID: String, name: String) -> HelperProbeEvidence? {
        lock.withLock {
            guard let observation = observations[observationID], let field = observation.fields[name],
                field.status == "read"
            else { return nil }
            return .init(observation: observation, fieldName: name, value: field.value, freshness: field.freshness)
        }
    }
    func publish(_ observation: HelperProbeObservation) throws {
        try lock.withLock {
            guard !closed else { throw HelperError.cancelled }
            guard observations[observation.observationID] == nil else { throw HelperError.conflict }
            guard observation.ok else { return }
            observations[observation.observationID] = observation
            newest[.init(probeID: observation.probeID, target: observation.target, scope: observation.scope)] =
                observation.observationID
        }
    }
    func close() {
        lock.withLock {
            closed = true
            observations.removeAll()
            newest.removeAll()
        }
    }
}

struct HelperProbeResult: Sendable {
    let observation: HelperJSON
    let redactor: HelperRedactor
}

@MainActor final class HelperProbeRunner {
    let target: HelperProbeTarget
    let evidence: HelperProbeEvidenceStore
    private let catalog: HelperProbeCatalog
    private let source: any HelperProbeSource
    private let clock: HelperClock
    private let uuid: @Sendable () -> String
    private enum Timeout: Error { case expired }

    init(
        catalog: HelperProbeCatalog, device: String, installationID: String, source: any HelperProbeSource,
        evidence: HelperProbeEvidenceStore = .init(), clock: HelperClock = .init(),
        uuid: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }
    ) throws {
        guard ["mac", "phone"].contains(device) else { throw HelperError.invalid }
        try HelperWire.uuid(.string(installationID))
        self.catalog = catalog
        self.target = .init(device: device, installationID: installationID)
        self.source = source
        self.evidence = evidence
        self.clock = clock
        self.uuid = uuid
    }

    func run(
        _ id: String, arguments: HelperJSON = .object([:]), redactor: HelperRedactor = .init(), deadline: Int64? = nil
    ) async throws -> HelperProbeResult {
        let definition = try catalog.validate(id: id, device: target.device, arguments: arguments)
        try Task.checkCancellation()
        let started = clock.monotonic()
        let remaining = deadline.map { $0 - started } ?? definition.timeoutMs
        guard remaining >= definition.timeoutMs else { throw HelperError.deadline }
        let timeoutMs = min(definition.timeoutMs, remaining)
        let snapshot: HelperProbeSnapshot
        do {
            snapshot = try await withThrowingTaskGroup(of: HelperProbeSnapshot.self) { group in
                group.addTask { try await self.source.collect(id, arguments: arguments) }
                group.addTask { [clock] in
                    try await clock.sleep(timeoutMs)
                    throw Timeout.expired
                }
                defer { group.cancelAll() }
                return try await group.next()!
            }
        } catch is Timeout {
            return try failed(definition, arguments: arguments, reason: "timeout", redactor: redactor)
        } catch is CancellationError {
            throw CancellationError()
        } catch let failure as HelperError {
            if failure == .cancelled { throw failure }
            return try failed(definition, arguments: arguments, reason: failure.rawValue, redactor: redactor)
        } catch {
            return try failed(definition, arguments: arguments, reason: "readFailed", redactor: redactor)
        }
        try Task.checkCancellation()
        guard clock.monotonic() - started < timeoutMs else {
            return try failed(definition, arguments: arguments, reason: "timeout", redactor: redactor)
        }
        try validate(snapshot, definition: definition)
        let raw = try observation(definition, arguments: arguments, fields: snapshot.fields)
        var updated = redactor
        var redactedFields = [String: HelperProbeField]()
        for name in snapshot.fields.keys.sorted() {
            let field = snapshot.fields[name]!
            redactedFields[name] = HelperProbeField(
                status: field.status, value: updated.redact(field.value, known: snapshot.knownLiterals),
                reason: field.reason.map { updated.redact($0, known: snapshot.knownLiterals) },
                freshness: field.freshness)
        }
        let redacted = HelperProbeObservation(
            observationID: raw.observationID, probeID: raw.probeID, target: raw.target,
            scope: raw.scope, source: raw.source, observedAtUtcMs: raw.observedAtUtcMs, fields: redactedFields
        ).json()
        guard try redacted.data().count <= HelperProbeCatalog.resultLimitBytes else {
            return try failed(
                definition, arguments: arguments, reason: "tooLarge", redactor: redactor,
                observationID: raw.observationID, observedAt: raw.observedAtUtcMs)
        }
        try Task.checkCancellation()
        try evidence.publish(raw)
        return .init(observation: redacted, redactor: updated)
    }

    private func observation(
        _ definition: HelperProbeDefinition, arguments: HelperJSON, fields: [String: HelperProbeField],
        observationID: String? = nil, observedAt: Int64? = nil
    ) throws -> HelperProbeObservation {
        let id = observationID ?? uuid()
        let at = observedAt ?? clock.utc()
        try HelperWire.uuid(.string(id))
        guard at >= 0 else { throw HelperError.invalid }
        return .init(
            observationID: id, probeID: definition.id, target: target,
            scope: definition.resolvedScope(arguments: arguments),
            source: definition.source, observedAtUtcMs: at, fields: fields)
    }

    private func failed(
        _ definition: HelperProbeDefinition, arguments: HelperJSON, reason: String, redactor: HelperRedactor,
        observationID: String? = nil, observedAt: Int64? = nil
    ) throws -> HelperProbeResult {
        try Task.checkCancellation()
        let result = try observation(
            definition, arguments: arguments, fields: definition.fields.mapValues { _ in .unreadable(reason) },
            observationID: observationID, observedAt: observedAt
        ).json()
        guard try result.data().count <= HelperProbeCatalog.resultLimitBytes else { throw HelperError.tooLarge }
        return .init(observation: result, redactor: redactor)
    }

    private func validate(_ snapshot: HelperProbeSnapshot, definition: HelperProbeDefinition) throws {
        guard Set(snapshot.fields.keys) == Set(definition.fields.keys) else { throw HelperError.invalid }
        for (name, field) in snapshot.fields {
            guard field.freshness.ageMs.map({ $0 >= 0 }) ?? true else { throw HelperError.invalid }
            if field.status == "read" {
                guard definition.fields[name]!.accepts(field.value), field.reason == nil,
                    field.freshness.kind == "cached"
                        || (field.freshness.kind == "current" && field.freshness.ageMs == 0)
                else { throw HelperError.invalid }
                try noNUL(field.value)
            } else {
                guard field.status == "unreadable", field.value == .null, let reason = field.reason, !reason.isEmpty,
                    field.freshness == .init(kind: "unknown", ageMs: nil)
                else { throw HelperError.invalid }
                try noNUL(.string(reason))
            }
        }
    }

    private func noNUL(_ value: HelperJSON) throws {
        if value.string?.contains("\0") == true { throw HelperError.invalid }
        for value in value.array ?? [] { try noNUL(value) }
    }
}
