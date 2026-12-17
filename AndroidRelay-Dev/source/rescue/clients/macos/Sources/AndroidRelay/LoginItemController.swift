import AndroidRelayCore
import Combine
import Foundation
import ServiceManagement

@MainActor protocol LoginItemServicing {
    var status: LoginItemController.State { get }
    func register() throws
    func unregister() async throws
    func openSettings()
}
@MainActor private final class SystemLoginItem: LoginItemServicing {
    private let service = SMAppService.loginItem(identifier: AppLaunchContract.loginItemBundleIdentifier)
    var status: LoginItemController.State {
        switch service.status {
        case .enabled: return .enabled
        case .notRegistered: return .disabled
        case .requiresApproval: return .requiresApproval
        case .notFound: return .unavailable
        @unknown default: return .unavailable
        }
    }
    func register() throws { try service.register() }
    func unregister() async throws { try await service.unregister() }
    func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}

@MainActor final class LoginItemController: ObservableObject {
    enum State: Equatable, Sendable {
        case checking, enabled, disabled, requiresApproval, unavailable, failed
        var isEnabled: Bool { self == .enabled }
    }
    @Published private(set) var state = State.checking
    @Published private(set) var requestedEnabled: Bool
    @Published private(set) var busy = false
    enum Failure: Equatable { case registration, unregistration, legacyMigration }
    @Published private(set) var failure: Failure?
    private let service: any LoginItemServicing
    private let defaults: UserDefaults
    private let preferenceKey = "startup.loginItem.requested"
    private let initializedKey = "startup.loginItem.registrationConfirmed.v2"
    private let migrationKey = "startup.loginItem.legacyRemoved.v1"
    private let migrateLegacy: @MainActor () async throws -> Void
    private var migrated = false
    init(
        service: (any LoginItemServicing)? = nil, defaults: UserDefaults = .standard,
        migrateLegacy: @escaping @MainActor () async throws -> Void = { try await LegacyLoginItemMigration().remove() }
    ) {
        self.service = service ?? SystemLoginItem()
        self.defaults = defaults
        self.migrateLegacy = migrateLegacy
        migrated = defaults.bool(forKey: migrationKey)
        requestedEnabled = defaults.object(forKey: preferenceKey) as? Bool ?? true
    }
    convenience init(activity: ActivityCenter) { self.init() }
    func enableIfNeeded() async {
        guard !busy else { return }
        busy = true
        let ready = await migrate()
        busy = false
        guard ready else { return }
        refresh()
        guard !defaults.bool(forKey: initializedKey) else { return }
        if requestedEnabled, state != .enabled && state != .requiresApproval {
            await setEnabled(true)
        } else if !requestedEnabled, state != .disabled {
            await setEnabled(false)
        } else {
            defaults.set(true, forKey: initializedKey)
        }
    }
    func refresh() {
        state = service.status
    }
    func setEnabled(_ value: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        requestedEnabled = value
        defaults.set(value, forKey: preferenceKey)
        guard await migrate() else { return }
        defaults.set(false, forKey: initializedKey)
        do {
            if value {
                if service.status != .enabled && service.status != .requiresApproval { try service.register() }
            } else {
                try await service.unregister()
            }
            failure = nil
            refresh()
            let registered = value ? state == .enabled || state == .requiresApproval : state == .disabled
            if registered {
                defaults.set(true, forKey: initializedKey)
            } else {
                failure = value ? .registration : .unregistration
                state = .failed
            }
        } catch {
            let actual = service.status
            state = actual == .requiresApproval ? .requiresApproval : .failed
            failure = value ? .registration : .unregistration
        }
    }
    private func migrate() async -> Bool {
        if migrated { return true }
        do {
            try await migrateLegacy()
            defaults.set(true, forKey: migrationKey)
            migrated = true
            failure = nil
            return true
        } catch {
            failure = .legacyMigration
            state = service.status
            return false
        }
    }
    func openSettings() { service.openSettings() }
}
