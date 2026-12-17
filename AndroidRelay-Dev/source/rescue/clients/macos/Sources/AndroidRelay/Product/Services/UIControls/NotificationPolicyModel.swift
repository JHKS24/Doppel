import AndroidRelayCore
import Foundation

@MainActor final class NotificationPolicyModel: ObservableObject {
    enum Enforcement: Equatable { case waitingForBackend, applied, pending, blocked(String) }
    @Published private(set) var policies: [String: NotificationAppPolicy]
    @Published private(set) var readCapabilities: [String: NotificationReadCapability] = [:]
    @Published private(set) var enforcement: [String: Enforcement] = [:]
    private let store: NotificationDestinationStore
    private let port: (any NotificationPolicyPort)?
    private var revisions: [String: UUID] = [:]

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

    func setDestination(_ destination: NotificationDestination, for package: String) async {
        var next = policy(for: package)
        next.destination = destination
        await commit(next, destinationOnly: true)
    }
    func setAutoRead(_ enabled: Bool, for package: String) async {
        guard !enabled || readCapability(for: package).supportsAutoRead else { return }
        var next = policy(for: package)
        next.autoRead = enabled
        await commit(next)
    }
    func disableIntegration(for package: String) async { await commit(policy(for: package).disablingIntegration()) }

    func reconcileSavedPolicies() async {
        guard let port else {
            if port == nil { policies.keys.forEach { enforcement[$0] = .waitingForBackend } }
            return
        }
        for package in readCapabilities.keys.filter({ policies[$0] == nil }).sorted() {
            readCapabilities[package] = await port.readCapability(packageName: package)
        }
        for policy in policies.values.sorted(by: { $0.packageName < $1.packageName }) {
            readCapabilities[policy.packageName] = await port.readCapability(packageName: policy.packageName)
            await apply(policy, reconciling: true)
        }
    }

    private func commit(_ next: NotificationAppPolicy, destinationOnly: Bool = false) async {
        policies[next.packageName] = next
        store.save(policies)
        await apply(next, destinationOnly: destinationOnly)
    }

    private func apply(_ next: NotificationAppPolicy, reconciling: Bool = false, destinationOnly: Bool = false) async {
        guard let port else {
            enforcement[next.packageName] = .waitingForBackend
            return
        }
        let revision = UUID()
        revisions[next.packageName] = revision
        enforcement[next.packageName] = .pending
        let result =
            reconciling
            ? await port.reconcile(next) : destinationOnly ? await port.applyDestination(next) : await port.apply(next)
        guard revisions[next.packageName] == revision else { return }
        switch result {
        case .applied: enforcement[next.packageName] = .applied
        case .pending: enforcement[next.packageName] = .pending
        case .blocked(let reason): enforcement[next.packageName] = .blocked(reason)
        }
    }
}
