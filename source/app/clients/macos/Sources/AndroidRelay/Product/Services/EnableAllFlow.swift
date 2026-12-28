import AndroidRelayCore
import Foundation

@MainActor final class EnableAllFlow: ObservableObject {
    enum Phase: Equatable {
        case idle
        case enabling
        case asking(step: Int, total: Int, feature: String, noticed: Bool = false)
        case done(Result)
        case statusUnavailable(StatusUnavailable)
    }

    struct StatusUnavailable: Equatable {
        let total: Int
        let phoneEnableFailures: Set<ProductFeature>
        var remaining: [ProductFeature: ProductFeatureSetupState] {
            Dictionary(uniqueKeysWithValues: ProductFeature.allCases.map { ($0, .pending) })
        }
    }

    struct Result: Equatable {
        let on: Int
        let total: Int
        let missing: [String]
        var remaining: [ProductFeature: ProductFeatureSetupState] = [:]
        var phoneOff: [String] = []
        var phoneEnableFailures: Set<ProductFeature> = []
        var primaryMacRequired = false
        var line: String { EnableAllFlow.summary(on: on, total: total, missing: missing, phoneOff: phoneOff) }
        var canContinue: Bool { !missing.isEmpty }
    }

    struct Hooks {
        var enableMac: @MainActor (@escaping @MainActor () -> Bool) async -> Void
        var askMacNotifications: @MainActor () async -> Void
        var missingPhone: @MainActor () -> [(category: PermissionRequestCategory, feature: String)]
        var askPhone: @MainActor (PermissionRequestCategory) async -> Void
        var phoneNotices: @MainActor () -> Bool = { false }
        var count: @MainActor () -> (on: Int, total: Int)
        var selectedDevice: @MainActor () -> Selection? = { nil }
        var remaining: @MainActor () -> [ProductFeature: ProductFeatureSetupState] = { [:] }
        var phoneOff: @MainActor () -> [String] = { [] }
        var phoneStatus: @MainActor () -> ProductStatus? = { nil }
        var enablePhone: (@MainActor (Selection, @escaping @MainActor () -> Bool) async throws -> Set<ProductFeature>)?
        var refreshPhone: (@MainActor (Selection) async throws -> Void)?
    }

    struct Selection: Equatable {
        let profileID: String
        let deviceID: String?
        let pairingID: String
    }

    static func selection(_ device: PairedDevice?) -> Selection? {
        guard let device, device.cleanupPending != true,
            let credentials = try? RelayPairingCredentials(device: device, commitFloor: { _ in })
        else { return nil }
        return Selection(profileID: device.id, deviceID: device.deviceID, pairingID: credentials.pairingID)
    }

    @Published private(set) var phase: Phase = .idle
    private let hooks: Hooks
    private var flowID: UUID?
    private var startingDevice: Selection?

    init(hooks: Hooks) { self.hooks = hooks }

    var running: Bool {
        switch phase {
        case .enabling, .asking: true
        default: false
        }
    }
    var statusUnavailable: StatusUnavailable? {
        if case .statusUnavailable(let failure) = phase { return failure }
        return nil
    }
    var canContinue: Bool {
        if case .done(let result) = phase { return result.canContinue }
        return statusUnavailable != nil
    }

    func selectionChanged(_ device: Selection?) {
        guard startingDevice != nil, device != startingDevice else { return }
        flowID = nil
        startingDevice = nil
        phase = .idle
    }

    func run(continuing: Bool = false) async {
        let selection = hooks.selectedDevice()
        selectionChanged(selection)
        guard !running, let device = selection else { return }
        let retryingStatus = statusUnavailable != nil
        var phoneEnableFailures: Set<ProductFeature> =
            switch phase {
            case .done(let result) where continuing: result.phoneEnableFailures
            case .statusUnavailable(let failure) where continuing: failure.phoneEnableFailures
            default: []
            }
        let id = UUID()
        flowID = id
        startingDevice = device
        func live() -> Bool {
            guard flowID == id else { return false }
            guard !Task.isCancelled, hooks.selectedDevice() == device else {
                flowID = nil
                startingDevice = nil
                phase = .idle
                return false
            }
            return true
        }
        defer { if flowID == id { flowID = nil } }
        phase = .enabling
        do {
            if !continuing {
                await hooks.enableMac(live)
                guard live() else { return }
                if let enablePhone = hooks.enablePhone {
                    phoneEnableFailures = try await enablePhone(device, live)
                    guard live() else { return }
                }
            } else if let refreshPhone = hooks.refreshPhone {
                try await refreshPhone(device)
                guard live() else { return }
            }
        } catch {
            guard live() else { return }
            if case PhoneFeatureSetupError.statusUnavailable(let failed) = error {
                phoneEnableFailures.formUnion(failed)
            }
            phase = .statusUnavailable(
                StatusUnavailable(total: hooks.count().total, phoneEnableFailures: phoneEnableFailures))
            return
        }
        if !continuing || retryingStatus {
            await hooks.askMacNotifications()
            guard live() else { return }
        }
        let missing = hooks.missingPhone()
        for (index, item) in missing.enumerated() {
            guard live() else { return }
            phase = .asking(
                step: index + 1, total: missing.count, feature: item.feature,
                noticed: hooks.phoneNotices())
            await hooks.askPhone(item.category)
            guard live() else { return }
        }
        phase = .done(completion(failures: phoneEnableFailures, status: hooks.phoneStatus()))
    }

    func refreshCompletion() {
        guard case .done(let prior) = phase, let status = hooks.phoneStatus(), status.connected,
            status.deviceID == startingDevice?.deviceID
        else { return }
        let updated = completion(failures: prior.phoneEnableFailures, status: status)
        if updated != prior { phase = .done(updated) }
    }

    private func completion(failures: Set<ProductFeature>, status: ProductStatus?) -> Result {
        let count = hooks.count()
        let stillOff = status.map { phone in failures.filter { phone.policy[$0.rawValue] == false } } ?? failures
        var seen = Set<String>()
        let missingFeatures = hooks.missingPhone().filter { $0.category != .phoneBluetooth }.map(\.feature).filter {
            seen.insert($0).inserted
        }
        return Result(
            on: count.on, total: count.total, missing: missingFeatures, remaining: hooks.remaining(),
            phoneOff: hooks.phoneOff(), phoneEnableFailures: stillOff,
            primaryMacRequired: status?.isPrimaryMac == false && !stillOff.isEmpty)
    }

    nonisolated static func summary(on: Int, total: Int, missing: [String], phoneOff: [String] = []) -> String {
        var parts = [L10n.render("\(total)개 중 \(on)개 켜짐")]
        if let first = missing.first {
            let names = missing.count == 1 ? first : L10n.render("\(first) 외 \(missing.count - 1)개")
            parts.append(L10n.render("\(names) 권한은 폰에서 허용이 필요해요"))
        }
        if let first = phoneOff.first {
            let names = phoneOff.count == 1 ? first : L10n.render("\(first) 외 \(phoneOff.count - 1)개")
            parts.append(L10n.render("\(names) 기능은 폰에서 켜야 해요"))
        }
        return parts.joined(separator: ", ")
    }

    nonisolated static func progress(_ phase: Phase) -> String? {
        switch phase {
        case .enabling: L10n.render("기능을 켜는 중")
        case .asking(let step, let total, let feature, let noticed):
            "\(step)/\(total), " + PermissionRequestPresentation.allowOnPhone(feature, noticed: noticed)
        default: nil
        }
    }
}

extension EnableAllFlow {
    static func missingPhone(status: ProductStatus?, excluded: Set<ProductFeature> = []) -> [(
        category: PermissionRequestCategory, feature: String
    )] {
        guard let status else { return [] }
        func phoneOn(_ feature: ProductFeature) -> Bool {
            status.policy[feature.rawValue] == true && !excluded.contains(feature)
        }
        var result: [(PermissionRequestCategory, String)] = []
        if phoneOn(.notifications), status.notificationAccessGranted == false {
            result.append((.phoneNotifications, ProductFeature.notifications.title))
        }
        if phoneOn(.messages), status.accessGranted(.messages) != true {
            result.append((.phoneMessages, ProductFeature.messages.title))
        }
        if phoneOn(.calls) {
            if status.accessGranted(.calls) != true {
                result.append((.phoneCalls, ProductFeature.calls.title))
            } else if status.nearbyAccessGranted == false {
                result.append((.phoneBluetooth, PermissionRequestPresentation.title(.phoneBluetooth)))
            }
        }
        if phoneOn(.photos), status.accessGranted(.photos) != true {
            result.append((.phonePhotos, ProductFeature.photos.title))
        }
        if phoneOn(.files), status.phoneSettingsRequestsSupported == true, status.accessGranted(.files) == false {
            result.append((.phoneFiles, ProductFeature.files.title))
        }
        return result
    }

    static func phoneOff(status: ProductStatus?) -> [String] {
        guard let status else { return [] }
        return V4SettingsEntry.allCases.filter { entry in
            !entry.features.isEmpty && entry.features.contains { status.policy[$0.rawValue] == false }
        }.map(\.title)
    }

    static func readiness(
        prefs: ProductPreferences, service: ProductService,
        macNotificationsReady: Bool? = nil
    ) -> [ProductFeature: ProductFeatureSetupState] {
        let status = service.readinessStatus
        return Dictionary(
            uniqueKeysWithValues: ProductFeature.allCases.map { feature in
                (
                    feature,
                    ProductFeatureReadiness.state(
                        feature, macEnabled: prefs.policy.permits(feature), connected: service.isConnected,
                        status: status, macNotificationsReady: macNotificationsReady)
                )
            })
    }
    static func setupReadiness(
        prefs: ProductPreferences, service: ProductService,
        macNotificationsReady: Bool? = nil, lastKnown: Bool = false
    ) -> [ProductFeature: ProductFeatureSetupState] {
        let status = service.readinessStatus
        return Dictionary(
            uniqueKeysWithValues: ProductFeature.allCases.map { feature in
                (
                    feature,
                    ProductFeatureReadiness.setupState(
                        feature, macEnabled: prefs.policy.permits(feature), connected: lastKnown || service.isConnected,
                        status: status, macNotificationsReady: macNotificationsReady)
                )
            })
    }
    static func unavailable(status: ProductStatus?, authorization: RelayUserNotifications.AuthorizationState) -> Set<
        ProductFeature
    > {
        guard let status, status.connected else { return [] }
        var features = Set<ProductFeature>()
        if status.isPrimaryMac == false { features.insert(.clipboard) }
        if status.policy[ProductFeature.notifications.rawValue] == true, status.notificationAccessGranted == true,
            authorization == .denied || authorization == .alertsDisabled
        {
            features.insert(.notifications)
        }
        return features
    }
    static func count(
        prefs: ProductPreferences, service: ProductService, macNotificationsReady: Bool? = nil,
        unavailable: Set<ProductFeature> = [], lastKnown: Bool = false
    ) -> (on: Int, total: Int) {
        let states = setupReadiness(
            prefs: prefs, service: service, macNotificationsReady: macNotificationsReady, lastKnown: lastKnown)
        return count(states: states, excluded: excluded(turnedOff: prefs.turnedOff, states: states).union(unavailable))
    }
    static func available(
        prefs: ProductPreferences, service: ProductService, macNotificationsReady: Bool?,
        unavailable: Set<ProductFeature>
    ) -> (on: Int, total: Int) {
        count(
            states: readiness(prefs: prefs, service: service, macNotificationsReady: macNotificationsReady),
            excluded: unavailable)
    }
    static func excluded(turnedOff: Set<ProductFeature>, states: [ProductFeature: ProductFeatureSetupState]) -> Set<
        ProductFeature
    > {
        turnedOff.filter { states[$0] == .macDisabled || states[$0] == .phoneDisabled }
    }
    static func count(states: [ProductFeature: ProductFeatureSetupState], excluded: Set<ProductFeature> = []) -> (
        on: Int, total: Int
    ) {
        let entries = V4SettingsEntry.allCases.filter {
            !$0.features.isEmpty && !$0.features.allSatisfy(excluded.contains)
        }
        let on = entries.filter { entry in
            entry.features.allSatisfy { excluded.contains($0) || states[$0] == .ready }
        }.count
        return (on, entries.count)
    }
}
