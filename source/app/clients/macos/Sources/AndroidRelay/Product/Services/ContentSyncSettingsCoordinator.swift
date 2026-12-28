import AndroidRelayCore
import Foundation

@MainActor final class ContentSyncSettingsCoordinator {
    enum State: Equatable { case synchronized, waitingForConnection, unsupported, synchronizing, retrying, failed }
    private(set) var state = State.synchronized
    private let stateChanged: @MainActor (State) -> Void
    struct Edit: Codable, Equatable {
        let value: Bool
        let generation: UUID
        var migration: Bool? = nil
    }
    private struct Migration: Codable {
        var firstDevice: String?
        var observedDevices: Set<String> = []
    }
    private var migration = Migration()
    typealias Request = @MainActor (String, [String: String]) async throws -> ContentSyncSettingsReply
    private let defaults: UserDefaults
    private let storageKey: String
    private let request: Request
    private let importPolicy: @MainActor (ContentSyncPolicy, [ContentSyncField: Bool]) -> Void
    private(set) var pending: [String: [String: Edit]]
    private(set) var current: ContentSyncPolicy?
    private var device: String?
    private var context: String?
    private var epoch = UUID()
    private var task: Task<Void, Never>?
    private var attempted: String?
    private var observationKey = ""
    init(
        defaults: UserDefaults = .standard, storageKey: String = "content-sync-pending-v1",
        request: @escaping Request,
        importPolicy: @escaping @MainActor (ContentSyncPolicy, [ContentSyncField: Bool]) -> Void,
        stateChanged: @escaping @MainActor (State) -> Void = { _ in }
    ) {
        self.stateChanged = stateChanged
        self.defaults = defaults
        self.storageKey = storageKey
        self.request = request
        self.importPolicy = importPolicy
        if let data = defaults.data(forKey: storageKey), data.count <= 64 * 1024,
            let decoded = try? JSONDecoder().decode([String: [String: Edit]].self, from: data), decoded.count <= 64,
            decoded.allSatisfy({
                $0.key.utf8.count <= 256 && $0.value.keys.allSatisfy { ContentSyncField(rawValue: $0) != nil }
            })
        {
            pending = decoded
        } else {
            pending = [:]
        }
        if let data = defaults.data(forKey: storageKey + ".migration-v1") {
            if data.count <= 32 * 1024, let decoded = try? JSONDecoder().decode(Migration.self, from: data),
                decoded.observedDevices.count <= 64,
                decoded.observedDevices.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 256 }),
                decoded.firstDevice.map({ !$0.isEmpty && $0.utf8.count <= 256 }) != false
            {
                migration = decoded
            } else {
                migration.firstDevice = "unavailable"
            }
        }
    }
    func displayedValue(_ field: ContentSyncField, fallback: Bool) -> Bool {
        device.flatMap { pending[$0]?[field.rawValue]?.value } ?? fallback
    }
    func edit(_ field: ContentSyncField, value: Bool, device: String) {
        guard !device.isEmpty, device.utf8.count <= 256, pending[device] != nil || pending.count < 64 else { return }
        pending[device, default: [:]][field.rawValue] = Edit(value: value, generation: UUID())
        save()
        publish()
        if self.device == device, context == nil {
            setState(state == .unsupported ? .unsupported : .waitingForConnection)
        }
        kick()
    }
    func discard(device: String) {
        pending.removeValue(forKey: device)
        save()
        if self.device == device { observe(device: nil, context: nil, policy: nil, observationKey: "") }
    }
    func retry() {
        guard task == nil, state == .failed || state == .retrying else { return }
        attempted = nil
        kick()
    }
    func observe(
        device: String?, context: String?, policy: ContentSyncPolicy?, observationKey: String,
        unavailable: State = .waitingForConnection, migrationValues: @autoclosure () -> [ContentSyncField: Bool]? = nil
    ) {
        if self.device != device || self.context != context {
            task?.cancel()
            task = nil
            epoch = UUID()
            attempted = nil
            current = nil
            self.device = device
            self.context = context
        }
        self.observationKey = observationKey
        guard let device, context != nil, let policy else {
            setState(self.device.flatMap { pending[$0] }?.isEmpty == false ? unavailable : .synchronized)
            return
        }
        prepareMigration(device: device, policy: policy, values: migrationValues)
        adopt(policy)
        withdrawMigrationIfPhoneChanged(device)
        publish()
        if pending[device]?.isEmpty != false { setState(.synchronized) }
        kick()
    }
    private func prepareMigration(device: String, policy: ContentSyncPolicy, values: () -> [ContentSyncField: Bool]?) {
        guard !device.isEmpty, device.utf8.count <= 256, !migration.observedDevices.contains(device) else { return }
        let isFirst = migration.firstDevice == nil
        if isFirst { migration.firstDevice = device }
        guard migration.observedDevices.count < 64 else { return }
        migration.observedDevices.insert(device)
        if isFirst, policy.revision == "0", let values = values(), values.count == 3,
            pending[device] != nil || pending.count < 64
        {
            for (field, value) in values where pending[device]?[field.rawValue] == nil {
                pending[device, default: [:]][field.rawValue] = Edit(value: value, generation: UUID(), migration: true)
            }
            save()
        }
        if let data = try? JSONEncoder().encode(migration) {
            defaults.set(data, forKey: storageKey + ".migration-v1")
        }
    }
    private func withdrawMigrationIfPhoneChanged(_ device: String) {
        guard let current, current.revision != "0", let edits = pending[device],
            edits.values.contains(where: { $0.migration == true })
        else { return }
        for (field, edit) in edits where edit.migration == true && pending[device]?[field] == edit {
            pending[device]?.removeValue(forKey: field)
        }
        if pending[device]?.isEmpty == true { pending.removeValue(forKey: device) }
        save()
    }
    private func setState(_ next: State) {
        guard next != state else { return }
        state = next
        stateChanged(next)
    }
    private func save() { if let data = try? JSONEncoder().encode(pending) { defaults.set(data, forKey: storageKey) } }
    private func values(_ device: String) -> [ContentSyncField: Bool] {
        Dictionary(
            uniqueKeysWithValues: (pending[device] ?? [:]).compactMap { key, edit in
                ContentSyncField(rawValue: key).map { ($0, edit.value) }
            })
    }
    private func adopt(_ policy: ContentSyncPolicy) {
        if current == nil || Int64(policy.revision)! >= Int64(current!.revision)! { current = policy }
    }
    private func publish() {
        if let device, let current { importPolicy(current, values(device)) }
    }
    private func kick() {
        guard task == nil, let device, let current, context != nil, pending[device]?.isEmpty == false else { return }
        let edits = pending[device]!.values.map { $0.generation.uuidString }.sorted().joined(separator: ",")
        let key = "\(observationKey)|\(current.revision)|\(edits)"
        guard attempted != key else { return }
        attempted = key
        setState(.synchronizing)
        let owner = epoch
        task = Task { [weak self] in
            guard let self else { return }
            defer {
                if owner == epoch {
                    task = nil
                    kick()
                }
            }
            do {
                let read = try await request(device, ["operation": "get"])
                guard live(owner, device) else { return }
                adopt(read.policy)
                withdrawMigrationIfPhoneChanged(device)
                publish()
                if pending[device]?.isEmpty != false {
                    setState(.synchronized)
                    return
                }
                for _ in 0..<3 {
                    guard live(owner, device), let policy = self.current, let sent = pending[device], !sent.isEmpty
                    else { return }
                    let observation = observationKey
                    let generations = sent.values.map { $0.generation.uuidString }.sorted().joined(separator: ",")
                    attempted = "\(observation)|\(policy.revision)|\(generations)"
                    var parameters = sent.mapValues { $0.value ? "true" : "false" }
                    parameters["operation"] = "patch"
                    parameters["expectedRevision"] = policy.revision
                    let reply = try await request(device, parameters)
                    guard live(owner, device) else { return }
                    adopt(reply.policy)
                    attempted = "\(observation)|\(self.current!.revision)|\(generations)"
                    if !reply.applied { withdrawMigrationIfPhoneChanged(device) }
                    if reply.applied {
                        for (field, edit) in sent where pending[device]?[field] == edit {
                            guard let typed = ContentSyncField(rawValue: field),
                                typed.value(in: reply.policy) == edit.value
                            else { continue }
                            pending[device]?.removeValue(forKey: field)
                        }
                        if pending[device]?.isEmpty == true { pending.removeValue(forKey: device) }
                        save()
                    }
                    publish()
                    if pending[device]?.isEmpty != false {
                        setState(.synchronized)
                        return
                    }
                }
                setState(.retrying)
            } catch {
                if live(owner, device) { setState(.failed) }
            }
        }
    }
    private func live(_ owner: UUID, _ target: String) -> Bool {
        !Task.isCancelled && epoch == owner && device == target && context != nil
    }
    func waitForIdle() async { while let task { await task.value } }
}
