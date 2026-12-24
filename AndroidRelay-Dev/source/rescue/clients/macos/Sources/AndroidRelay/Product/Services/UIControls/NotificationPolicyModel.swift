import AndroidRelayCore
import Foundation

@MainActor final class NotificationPolicyModel: ObservableObject {
    enum Enforcement: Equatable { case waitingForBackend, applied, pending, blocked(String) }
    @Published private(set) var policies: [String: NotificationAppPolicy]
    @Published private(set) var readCapabilities: [String: NotificationReadCapability] = [:]
    @Published private(set) var enforcement: [String: Enforcement] = [:]
    private let store: NotificationDestinationStore
    private let port: (any NotificationPolicyPort)?
    private enum Change { case reconcile, destination, update }
    private struct Pending {
        let change: Change
        let target: NotificationPolicyTarget?
        func matches(_ current: NotificationPolicyTarget?) -> Bool {
            target?.deviceID == current?.deviceID
                && (target?.profileID == nil || target?.profileID == current?.profileID)
        }
    }
    private var pending: [String: Pending] = [:]
    private var applying: [String: Task<Void, Never>] = [:]

    init(store: NotificationDestinationStore, port: (any NotificationPolicyPort)? = nil) {
        self.store = store
        self.port = port
        policies = store.load()
    }

    func policy(for package: String) -> NotificationAppPolicy {
        policies[package] ?? NotificationAppPolicy(packageName: package)
    }
    func readCapability(for package: String) -> NotificationReadCapability {
        readCapabilities[package] ?? (port == nil ? .unsupported : .unknown)
    }

    func refreshCapability(for package: String) async {
        guard let port else {
            readCapabilities[package] = .unsupported
            return
        }
        readCapabilities[package] = await port.readCapability(packageName: package)
    }

    func setDestination(_ destination: NotificationDestination, for package: String, device: String? = nil) async {
        if destination == .both, policy(for: package).autoRead, let port,
            await port.readCapability(packageName: package) == .unsupported
        {
            enforcement[package] = .blocked(L10n.render("앱이 의미가 확인된 읽음 동작을 제공하지 않아요"))
            return
        }
        if let device, port?.policyTarget?.deviceID != device { return }
        var next = policy(for: package)
        next.destination = destination
        await commit(next, change: .destination)
    }
    func setAutoRead(_ enabled: Bool, for package: String) async {
        guard !enabled || readCapability(for: package).supportsAutoRead else { return }
        var next = policy(for: package)
        next.autoRead = enabled
        await commit(next)
    }
    func disableIntegration(for package: String) async { await commit(policy(for: package).disablingIntegration()) }
    func restore(_ policy: NotificationAppPolicy) async { await commit(policy, change: .destination) }

    func reconcileSavedPolicies() async {
        guard let port else {
            if port == nil { policies.keys.forEach { enforcement[$0] = .waitingForBackend } }
            return
        }
        for package in readCapabilities.keys.filter({ policies[$0] == nil }).sorted() {
            readCapabilities[package] = await port.readCapability(packageName: package)
        }
        for package in policies.keys.sorted() {
            readCapabilities[package] = await port.readCapability(packageName: package)
            await apply(package, change: .reconcile)
        }
        await port.finishReconciling()
    }

    private func commit(_ next: NotificationAppPolicy, change: Change = .update) async {
        policies[next.packageName] = next
        store.save(policies)
        await apply(next.packageName, change: change)
    }

    private func apply(_ package: String, change: Change) async {
        guard let port else {
            enforcement[package] = .waitingForBackend
            return
        }
        let target = port.policyTarget
        if change != .reconcile || pending[package]?.matches(target) != true {
            pending[package] = Pending(change: change, target: target)
        }
        if let task = applying[package] { return await task.value }
        enforcement[package] = .pending
        let task = Task {
            defer { applying[package] = nil }
            while let request = pending.removeValue(forKey: package) {
                guard request.matches(port.policyTarget) else {
                    enforcement[package] = .pending
                    continue
                }
                let next = policy(for: package)
                let result: NotificationPolicyApplyResult
                switch request.change {
                case .reconcile: result = await port.reconcile(next)
                case .destination: result = await port.applyDestination(next)
                case .update: result = await port.apply(next)
                }
                if pending[package] != nil { continue }
                switch result {
                case .applied: enforcement[package] = .applied
                case .pending: enforcement[package] = .pending
                case .blocked(let reason): enforcement[package] = .blocked(reason)
                }
            }
        }
        applying[package] = task
        await task.value
    }
}
