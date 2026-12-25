import Foundation

final class RelayReadDeltas: @unchecked Sendable {
    let notifications = RelayNotificationDeltas()
    private let lock = NSLock()
    private var bases: [V2Domain: [V2Snapshot]] = [:]
    private var pushedStatus: [V2Snapshot] = []

    func request(_ request: V2ProductRequest) throws -> V2ProductRequest {
        var parameters = request.parameters
        if request.action == "notifications" || request.action == "relayPing" {
            if request.action == "notifications", let token = notifications.reference(for: request) {
                parameters["rowBase"] = .string(token)
            }
            if let latest = lock.withLock({ pushedStatus.first }) {
                parameters["statusBase"] = .string(latest.observation.sequence)
            }
            if parameters == request.parameters { return request }
        } else {
            let domain: V2Domain
            switch request.action {
            case "status": domain = .device
            case "callState" where request.parameters["audioEvidenceRequestID"] == nil: domain = .calls
            default: return request
            }
            guard let base = lock.withLock({ bases[domain]?.first }) else { return request }
            parameters["readBase"] = .string(base.observation.sequence)
        }
        return try V2ProductRequest(
            requestID: request.requestID, action: request.action,
            leaseID: request.leaseID, parameters: parameters)
    }

    func remember(_ snapshot: V2Snapshot, push: Bool = false) {
        let observation = snapshot.observation
        guard observation.delivery == .live, observation.domain == .device || observation.domain == .calls else {
            return
        }
        lock.withLock {
            if push {
                guard observation.domain == .device else { return }
                let late =
                    pushedStatus.first.map {
                        $0.observation.sourceEpoch == observation.sourceEpoch
                            && (UInt64($0.observation.sequence) ?? 0) > (UInt64(observation.sequence) ?? 0)
                    } ?? false
                pushedStatus.insert(snapshot, at: late ? 1 : 0)
                if pushedStatus.count > 3 { pushedStatus.removeLast() }
                return
            }
            let last = bases[observation.domain]?.first
            if let last, last.observation.sourceEpoch == observation.sourceEpoch {
                guard let old = UInt64(last.observation.sequence), let new = UInt64(observation.sequence), new > old
                else { return }
                bases[observation.domain] = [snapshot, last]
            } else {
                bases[observation.domain] = [snapshot]
            }
        }
    }

    func expandReply(_ result: [String: V2JSONValue], action: String?) throws -> V2Snapshot {
        let domain: V2Domain
        switch (action, result["type"]) {
        case ("status", .string("statusDelta")): domain = .device
        case ("callState", .string("callStateDelta")): domain = .calls
        default: throw V2Error.invalid
        }
        guard result.count == 7, case .string(let reference) = result["readBase"],
            case .object(let changes) = result["changes"], case .string(let sequence) = result["sequence"],
            case .integer(let wall) = result["observedAtMs"], case .integer(let elapsed) = result["observedElapsedMs"],
            case .integer(let age) = result["ageAtSendMs"]
        else { throw V2Error.invalid }
        guard let base = lock.withLock({ bases[domain]?.first { $0.observation.sequence == reference } }) else {
            throw ConnectionEngineError.staleObservation
        }
        let current = try V2Observation(
            sourceEpoch: base.observation.sourceEpoch, domain: domain, sequence: sequence,
            observedAtMs: wall, observedElapsedMs: elapsed, ageAtSendMs: age, delivery: .live,
            callGeneration: base.observation.callGeneration)
        return try restore(changes, base: base, current: current)
    }

    func expand(_ snapshot: V2Snapshot) throws -> V2Snapshot {
        guard let reference = snapshot.payload["readBase"] else { return snapshot }
        let current = snapshot.observation
        guard case .string(let sequence) = reference, case .object(let changes) = snapshot.payload["changes"],
            snapshot.payload.count == 2, current.delivery == .live,
            let base = lock.withLock({
                bases[current.domain]?.first { $0.observation.sequence == sequence }
                    ?? pushedStatus.first {
                        $0.observation.domain == current.domain && $0.observation.sequence == sequence
                    }
            })
        else { throw ConnectionEngineError.staleObservation }
        return try restore(changes, base: base, current: current)
    }

    private func restore(_ changes: [String: V2JSONValue], base: V2Snapshot, current: V2Observation) throws
        -> V2Snapshot
    {
        guard base.observation.sourceEpoch == current.sourceEpoch,
            base.observation.callGeneration == current.callGeneration,
            let old = UInt64(base.observation.sequence), let new = UInt64(current.sequence), new > old
        else {
            throw ConnectionEngineError.staleObservation
        }
        let full = try V2Snapshot(observation: current, payload: apply(changes, to: base.payload))
        _ = try V2JSON.encode(full)
        return full
    }

    private func apply(_ changes: [String: V2JSONValue], to base: [String: V2JSONValue]) throws -> [String: V2JSONValue]
    {
        var result = base
        for (key, change) in changes {
            if change == .array([]) {
                guard result.removeValue(forKey: key) != nil else { throw V2Error.invalid }
            } else {
                result[key] = try update(base[key], with: change)
            }
        }
        return result
    }

    private func update(_ old: V2JSONValue?, with change: V2JSONValue) throws -> V2JSONValue {
        switch (old, change) {
        case (_, .array(let values)) where values.count == 1:
            return values[0]
        case (.object(let base), .object(let changes)):
            return .object(try apply(changes, to: base))
        case (.array(var base), .object(let changes)):
            for (key, value) in changes {
                guard let index = Int(key), String(index) == key, base.indices.contains(index) else {
                    throw V2Error.invalid
                }
                base[index] = try update(base[index], with: value)
            }
            return .array(base)
        default: throw V2Error.invalid
        }
    }
}
