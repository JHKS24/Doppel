import AndroidRelayCore
import Combine
import Foundation

enum DeveloperScreenMode: String, Codable, CaseIterable, Sendable { case automatic, wirelessADB }

@MainActor final class ProductPreferences: ObservableObject {
    struct EffectiveScreenTransport: Equatable {
        enum Source: Equatable { case policy, network }
        let transport: MobileScreenTransport
        let source: Source
    }
    @Published private(set) var policy = ProductPolicy()
    @Published private(set) var clipboardHistoryLimitMiB = ClipboardHistoryStore.defaultPayloadLimitMiB
    private static let clipboardPayloadLimitKey = "clipboard.historyPayloadLimitMiB.v1"
    @Published private(set) var developerScreenMode: DeveloperScreenMode = .automatic
    var effectiveDeveloperScreenMode: DeveloperScreenMode { policy.developer ? developerScreenMode : .automatic }
    @Published private(set) var screenNetworkChoices: [String: MobileScreenTransport] = [:]
    @Published private(set) var screenNetworkChoicesUnavailable = false
    @Published private(set) var loadState: ProductPolicyLoadState = .missing
    var canEdit: Bool { isAuthority && loadState != .invalid }
    let isAuthority: Bool
    private let defaults: UserDefaults
    private var disconnectIntentPending = false
    private var snapshotCache = ProductPolicySnapshotCache()
    private var observer: NSObjectProtocol?
    private let notification = Notification.Name(RelayIdentity.current.scoped("local.androidrelay.policy.changed"))
    init(
        authority: Bool,
        defaults: UserDefaults = UserDefaults(suiteName: RelayIdentity.current.scoped("local.androidrelay.product"))!
    ) {
        isAuthority = authority
        self.defaults = defaults
        reload()
        observer = DistributedNotificationCenter.default().addObserver(
            forName: notification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
    }
    func set(_ feature: ProductFeature, enabled: Bool) {
        guard canEdit else { return }
        if enabled { policy.enabled.insert(feature) } else { policy.enabled.remove(feature) }
        var off = turnedOff
        if enabled { off.remove(feature) } else { off.insert(feature) }
        defaults.set(off.map(\.rawValue).sorted(), forKey: Self.turnedOffKey)
        save()
    }
    static let turnedOffKey = "features.turnedOff.v1"
    var turnedOff: Set<ProductFeature> {
        Set((defaults.stringArray(forKey: Self.turnedOffKey) ?? []).compactMap(ProductFeature.init(rawValue:)))
    }
    func setDeveloper(_ enabled: Bool) {
        guard canEdit else { return }
        policy.developer = enabled
        save()
    }
    func setDeveloperScreenMode(_ mode: DeveloperScreenMode) {
        guard canEdit else { return }
        developerScreenMode = mode
        defaults.set(mode.rawValue, forKey: "developer.screenMode.v1")
        save()
    }
    func setAppearance(_ name: String) {
        guard canEdit else { return }
        policy.appearance = name
        save()
    }
    func setAccentColor(_ color: ProductAccentColor) {
        guard canEdit else { return }
        policy.accentColor = color
        save()
    }
    func setAutomaticClipboard(_ enabled: Bool) {
        guard canEdit else { return }
        if enabled, !policy.clipboardMacToPhone, !policy.clipboardPhoneToMac {
            policy.clipboardMacToPhone = true
            policy.clipboardPhoneToMac = true
        }
        policy.automaticClipboard = enabled
        save()
    }
    var savedContentSyncMigrationValues: [ContentSyncField: Bool]? {
        guard isAuthority, loadState == .loaded, let data = defaults.data(forKey: "policy.v1"),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            object["automaticContentSync"] as? Bool != nil,
            object["allowCellularContentSync"] as? Bool != nil,
            object["allowMeteredContentSync"] as? Bool != nil
        else { return nil }
        return [
            .automaticContentSync: policy.automaticContentSync,
            .allowCellularContentSync: policy.allowCellularContentSync,
            .allowMeteredContentSync: policy.allowMeteredContentSync,
        ]
    }
    func importContentSyncPolicy(_ value: ContentSyncPolicy, pending: [ContentSyncField: Bool] = [:]) {
        guard canEdit else { return }
        let automatic = pending[.automaticContentSync] ?? value.automaticContentSync
        let cellular = pending[.allowCellularContentSync] ?? value.allowCellularContentSync
        let metered = pending[.allowMeteredContentSync] ?? value.allowMeteredContentSync
        guard
            policy.automaticContentSync != automatic || policy.allowCellularContentSync != cellular
                || policy.allowMeteredContentSync != metered
        else { return }
        policy.automaticContentSync = automatic
        policy.allowCellularContentSync = cellular
        policy.allowMeteredContentSync = metered
        save()
    }
    func setAutomaticContentSync(_ enabled: Bool) {
        guard canEdit else { return }
        policy.automaticContentSync = enabled
        save()
    }
    func setAllowCellularContentSync(_ enabled: Bool) {
        guard canEdit else { return }
        policy.allowCellularContentSync = enabled
        save()
    }
    func setAllowMeteredContentSync(_ enabled: Bool) {
        guard canEdit else { return }
        policy.allowMeteredContentSync = enabled
        save()
    }
    func setClipboardDirection(_ direction: ClipboardDirection, enabled: Bool) {
        guard canEdit else { return }
        switch direction {
        case .macToPhone: policy.clipboardMacToPhone = enabled
        case .phoneToMac: policy.clipboardPhoneToMac = enabled
        }
        save()
    }
    func setClipboardHistoryLimitMiB(_ value: Int) {
        guard canEdit, ClipboardHistoryStore.payloadLimitMiBRange.contains(value),
            clipboardHistoryLimitMiB != value
        else { return }
        clipboardHistoryLimitMiB = value
        defaults.set(value, forKey: Self.clipboardPayloadLimitKey)
        defaults.synchronize()
        DistributedNotificationCenter.default().postNotificationName(notification, object: nil)
    }
    func setClipboardHistoryLimit(_ value: Int) {
        guard canEdit, value >= 0 else { return }
        policy.clipboardHistoryLimit = value
        save()
    }
    func setMacNotificationMode(_ mode: MacNotificationMode) {
        guard canEdit else { return }
        policy.macNotificationMode = mode
        save()
    }
    func setMacNotificationMode(_ mode: MacNotificationMode?, for packageName: String, appName: String) {
        guard canEdit, AndroidPackageName.isNotificationSource(packageName) else { return }
        policy.macNotificationOverrides[packageName] = mode
        policy.macNotificationAppNames[packageName] = String(appName.prefix(128))
        save()
    }
    func setAutomaticTransport(_ enabled: Bool) {
        guard canEdit else { return }
        policy.automaticTransport = enabled
        save()
    }
    func setTransportSelection(_ selection: ProductTransportSelection) {
        guard canEdit else { return }
        policy.transportSelection = selection
        save()
    }
    func setRelayServerURL(_ value: String) {
        guard canEdit else { return }
        policy.relayServerURL = value
        save()
    }
    func setScreenADBPort(_ value: Int) {
        guard canEdit else { return }
        policy.screenADBPort = min(max(value, 1), 65_535)
        save()
    }
    func setMobileScreenTransport(_ value: MobileScreenTransport) {
        guard canEdit else { return }
        if value != policy.mobileScreenTransport, !screenNetworkChoicesUnavailable {
            defaults.removeObject(forKey: "connection.screenNetworkChoices.v2")
            screenNetworkChoices = [:]
        }
        policy.mobileScreenTransport = value
        save()
    }
    func setMobileScreenMaxSize(_ value: Int) {
        guard canEdit else { return }
        policy.mobileScreenProfile = .custom
        policy.mobileScreenMaxSize = min(max(value, 640), 2_560)
        save()
    }
    func setMobileScreenBitRate(_ value: Int) {
        guard canEdit else { return }
        policy.mobileScreenProfile = .custom
        policy.mobileScreenBitRateMbps = ProductPolicy.mobileScreenBitRate(value)
        save()
    }
    func setMobileScreenMaxFPS(_ value: Int) {
        guard canEdit else { return }
        policy.mobileScreenProfile = .custom
        policy.mobileScreenMaxFPS = min(max(value, 5), 60)
        save()
    }
    func setMobileScreenCodec(_ value: ScrcpyVideoCodec) {
        guard canEdit else { return }
        policy.mobileScreenProfile = .custom
        policy.mobileScreenCodec = value
        save()
    }
    func setMobileScreenProfile(_ profile: MobileScreenProfile) {
        guard canEdit else { return }
        policy.applyMobileScreenProfile(profile)
        save()
    }
    func setAudioCaptureMode(_ mode: AudioCaptureMode) {
        guard canEdit else { return }
        policy.audioCaptureMode = mode
        save()
    }
    func setTrackpadSensitivity(_ value: Double) {
        guard canEdit else { return }
        policy.trackpadSensitivity = ScrcpyOptions.normalizedTrackpadSensitivity(value)
        save()
    }
    func setScrollSensitivity(_ value: Double) {
        guard canEdit else { return }
        policy.scrollSensitivity = ScrcpyOptions.normalizedScrollSensitivity(value)
        save()
    }
    func setConnection(enabled: Bool, pausedUntil: Double = 0) {
        guard canEdit else { return }
        disconnectIntentPending = false
        policy.connectionEnabled = enabled
        policy.pauseUntilEpochSeconds = pausedUntil
        save()
    }
    func persistDisconnectIntent() {
        guard canEdit else { return }
        disconnectIntentPending = true
        var disconnected = policy
        disconnected.connectionEnabled = false
        disconnected.pauseUntilEpochSeconds = 0
        disconnected.revision += 1
        do {
            defaults.set(try JSONEncoder().encode(disconnected), forKey: "policy.v1")
            defaults.synchronize()
        } catch { assertionFailure("Value-only policy encoding failed") }
    }
    func screenTransport(for network: String) -> MobileScreenTransport {
        effectiveScreenTransport(for: network).transport
    }
    func effectiveScreenTransport(for network: String) -> EffectiveScreenTransport {
        if let choice = screenNetworkChoices[network] { return .init(transport: choice, source: .network) }
        return .init(transport: policy.mobileScreenTransport, source: .policy)
    }
    func setScreenTransport(_ transport: MobileScreenTransport, for network: String) {
        guard canEdit, !screenNetworkChoicesUnavailable, Self.isNetworkKey(network) else { return }
        var saved = defaults.dictionary(forKey: "connection.screenNetworkChoices.v2") as? [String: String] ?? [:]
        if saved.count >= 32, saved[network] == nil { saved.removeValue(forKey: saved.keys.sorted().first!) }
        saved[network] = transport.rawValue
        defaults.set(saved, forKey: "connection.screenNetworkChoices.v2")
        screenNetworkChoices = saved.compactMapValues(MobileScreenTransport.init(rawValue:))
        DistributedNotificationCenter.default().postNotificationName(notification, object: nil)
    }
    func clearScreenTransport(for network: String) {
        guard canEdit, !screenNetworkChoicesUnavailable else { return }
        screenNetworkChoices.removeValue(forKey: network)
        defaults.set(screenNetworkChoices.mapValues(\.rawValue), forKey: "connection.screenNetworkChoices.v2")
        DistributedNotificationCenter.default().postNotificationName(notification, object: nil)
    }
    private static func isNetworkKey(_ value: String) -> Bool {
        value == "unknown" || (value.count == 64 && value.allSatisfy(\.isHexDigit))
    }
    func resetUnreadableScreenNetworkChoices() {
        guard isAuthority, screenNetworkChoicesUnavailable else { return }
        if let original = defaults.object(forKey: "connection.screenNetworkChoices.v2") {
            defaults.set(original, forKey: "connection.screenNetworkChoices.v2.unreadable")
        }
        defaults.removeObject(forKey: "connection.screenNetworkChoices.v2")
        reload()
        DistributedNotificationCenter.default().postNotificationName(notification, object: nil)
    }
    func resetUnreadableSettings() {
        guard isAuthority else { return }
        if let original = defaults.object(forKey: "policy.v1") {
            defaults.set(original, forKey: "policy.v1.unreadable")
        }
        if let choices = defaults.object(forKey: "connection.screenNetworkChoices.v2") {
            defaults.set(choices, forKey: "connection.screenNetworkChoices.v2.unreadable")
            defaults.removeObject(forKey: "connection.screenNetworkChoices.v2")
        }
        defaults.removeObject(forKey: "developer.screenMode.v1")
        developerScreenMode = .automatic
        defaults.removeObject(forKey: Self.turnedOffKey)
        policy = ProductPolicy()
        loadState = .loaded
        save()
        reload()
    }
    func helperBundle(_ group: String, subject: String? = nil) throws -> SettingBundle {
        guard canEdit else { throw HelperError.unavailable }
        let values: HelperJSON
        switch group {
        case "mac.routing":
            values = .object([
                "automaticTransport": .bool(policy.automaticTransport),
                "connectionMode": .string(policy.connectionMode.rawValue),
            ])
        case "mac.screenRoute":
            if let subject {
                values = .object([
                    "network": .string(subject), "present": .bool(screenNetworkChoices[subject] != nil),
                    "transport": screenNetworkChoices[subject].map { .string($0.rawValue) } ?? .null,
                ])
            } else {
                values = .object([
                    "transport": .string(policy.mobileScreenTransport.rawValue),
                    "choices": .array(
                        screenNetworkChoices.sorted { $0.key < $1.key }.map {
                            .object(["network": .string($0.key), "transport": .string($0.value.rawValue)])
                        }),
                ])
            }
        case "mac.internetQuality": values = Self.helperQuality(policy)
        case "mac.clipboard":
            values = .object([
                "automatic": .bool(policy.automaticClipboard), "macToPhone": .bool(policy.clipboardMacToPhone),
                "phoneToMac": .bool(policy.clipboardPhoneToMac),
            ])
        case "mac.developerScreenMode":
            guard policy.developer else { throw HelperError.unavailable }
            values = .object(["value": .string(developerScreenMode.rawValue)])
        default: throw HelperError.unsupported
        }
        return SettingBundle(groupID: group, values: values)
    }
    private static func helperQuality(_ policy: ProductPolicy) -> HelperJSON {
        .object([
            "profile": .string(policy.mobileScreenProfile.rawValue), "size": .int(Int64(policy.mobileScreenMaxSize)),
            "bitrate": .int(Int64(policy.mobileScreenBitRateMbps)), "fps": .int(Int64(policy.mobileScreenMaxFPS)),
            "codec": .string(policy.mobileScreenCodec.rawValue),
        ])
    }
    func helperIntended(_ change: ValidatedChange, before: SettingBundle) throws -> SettingBundle {
        var value = before.values
        switch change.actionID {
        case "mac.transportSelection":
            var copy = policy
            guard let selection = ProductTransportSelection(rawValue: change.value.string ?? "") else {
                throw HelperError.invalid
            }
            copy.transportSelection = selection
            value = .object([
                "automaticTransport": .bool(copy.automaticTransport),
                "connectionMode": .string(copy.connectionMode.rawValue),
            ])
        case "mac.mobileScreenTransport":
            value = value.setting("transport", change.value)
            if before.values["transport"] != change.value { value = value.setting("choices", .array([])) }
        case "mac.clearScreenNetworkChoice": value = value.setting("present", .bool(false)).setting("transport", .null)
        case "mac.mobileScreenProfile":
            var copy = policy
            guard let profile = MobileScreenProfile(rawValue: change.value.string ?? "") else {
                throw HelperError.invalid
            }
            copy.applyMobileScreenProfile(profile)
            value = Self.helperQuality(copy)
        case "mac.internetScreenQuality":
            guard let bitrate = change.value["bitrate"].int else { throw HelperError.invalid }
            value = change.value.setting("profile", .string("custom")).setting(
                "bitrate", .int(Int64(ProductPolicy.mobileScreenBitRate(Int(bitrate)))))
        case "mac.clipboardAuto":
            value = change.value
            if value["automatic"].bool == true, value["macToPhone"].bool == false, value["phoneToMac"].bool == false {
                value = value.setting("macToPhone", .bool(true)).setting("phoneToMac", .bool(true))
            }
        case "mac.developerScreenMode": value = .object(["value": change.value])
        default: throw HelperError.unsupported
        }
        return SettingBundle(groupID: before.groupID, values: value)
    }
    func helperWrite(_ desired: SettingBundle, expecting: SettingBundle) throws -> SettingBundle {
        let subject = expecting.values["network"].string
        guard try helperBundle(expecting.groupID, subject: subject) == expecting else { throw HelperError.conflict }
        let v = desired.values
        switch desired.groupID {
        case "mac.routing":
            guard let automatic = v["automaticTransport"].bool,
                let mode = ProductConnectionMode(rawValue: v["connectionMode"].string ?? "")
            else { throw HelperError.invalid }
            policy.automaticTransport = automatic
            policy.connectionMode = mode
            save()
        case "mac.screenRoute":
            if let subject {
                guard !screenNetworkChoicesUnavailable else { throw HelperError.unavailable }
                if v["present"].bool == true {
                    guard let transport = MobileScreenTransport(rawValue: v["transport"].string ?? "") else {
                        throw HelperError.invalid
                    }
                    guard screenNetworkChoices[subject] != nil || screenNetworkChoices.count < 32 else {
                        throw HelperError.conflict
                    }
                    setScreenTransport(transport, for: subject)
                } else {
                    clearScreenTransport(for: subject)
                }
            } else {
                guard let transport = MobileScreenTransport(rawValue: v["transport"].string ?? ""),
                    let choices = v["choices"].array, choices.count <= 32
                else { throw HelperError.invalid }
                var map = [String: MobileScreenTransport]()
                for row in choices {
                    guard let key = row["network"].string, Self.isNetworkKey(key),
                        let choice = MobileScreenTransport(rawValue: row["transport"].string ?? "")
                    else { throw HelperError.invalid }
                    map[key] = choice
                }
                policy.mobileScreenTransport = transport
                if !screenNetworkChoicesUnavailable {
                    screenNetworkChoices = map
                    defaults.set(map.mapValues(\.rawValue), forKey: "connection.screenNetworkChoices.v2")
                }
                save()
            }
        case "mac.internetQuality":
            guard let profile = MobileScreenProfile(rawValue: v["profile"].string ?? ""),
                let codec = ScrcpyVideoCodec(rawValue: v["codec"].string ?? ""),
                let size = v["size"].int, let bitrate = v["bitrate"].int, let fps = v["fps"].int
            else { throw HelperError.invalid }
            policy.mobileScreenProfile = profile
            policy.mobileScreenMaxSize = Int(size)
            policy.mobileScreenBitRateMbps = ProductPolicy.mobileScreenBitRate(Int(bitrate))
            policy.mobileScreenMaxFPS = Int(fps)
            policy.mobileScreenCodec = codec
            save()
        case "mac.clipboard":
            guard let automatic = v["automatic"].bool, let to = v["macToPhone"].bool, let from = v["phoneToMac"].bool
            else { throw HelperError.invalid }
            policy.automaticClipboard = automatic
            policy.clipboardMacToPhone = to
            policy.clipboardPhoneToMac = from
            save()
        case "mac.developerScreenMode":
            guard let mode = DeveloperScreenMode(rawValue: v["value"].string ?? "") else { throw HelperError.invalid }
            setDeveloperScreenMode(mode)
        default: throw HelperError.unsupported
        }
        return try helperBundle(desired.groupID, subject: subject)
    }
    private func save() {
        guard canEdit else { return }
        policy.revision += 1
        var saved = policy
        if disconnectIntentPending {
            saved.connectionEnabled = false
            saved.pauseUntilEpochSeconds = 0
        }
        do {
            defaults.set(try JSONEncoder().encode(saved), forKey: "policy.v1")
            defaults.synchronize()
            DistributedNotificationCenter.default().postNotificationName(notification, object: nil)
        } catch { assertionFailure("Value-only policy encoding failed") }
    }
    func reload() {
        defaults.synchronize()
        let storedLimit = defaults.object(forKey: Self.clipboardPayloadLimitKey) as? Int
        let payloadLimit =
            storedLimit.flatMap { ClipboardHistoryStore.payloadLimitMiBRange.contains($0) ? $0 : nil }
            ?? ClipboardHistoryStore.defaultPayloadLimitMiB
        if clipboardHistoryLimitMiB != payloadLimit { clipboardHistoryLimitMiB = payloadLimit }
        let mode =
            defaults.string(forKey: "developer.screenMode.v1").flatMap(DeveloperScreenMode.init(rawValue:))
            ?? .automatic
        if developerScreenMode != mode { developerScreenMode = mode }
        let current = snapshotCache.policy(from: defaults.data(forKey: "policy.v1"))
        var nextLoadState = snapshotCache.state
        if defaults.object(forKey: "policy.v1") != nil, defaults.data(forKey: "policy.v1") == nil {
            nextLoadState = .invalid
        }
        if let raw = defaults.object(forKey: "connection.screenNetworkChoices.v2") {
            if let choices = raw as? [String: String], choices.count <= 32,
                choices.values.allSatisfy({ MobileScreenTransport(rawValue: $0) != nil }),
                choices.keys.allSatisfy(Self.isNetworkKey)
            {
                let decoded = choices.compactMapValues(MobileScreenTransport.init(rawValue:))
                if decoded != screenNetworkChoices { screenNetworkChoices = decoded }
                if screenNetworkChoicesUnavailable { screenNetworkChoicesUnavailable = false }
            } else {
                if !screenNetworkChoicesUnavailable { screenNetworkChoicesUnavailable = true }
                if !screenNetworkChoices.isEmpty { screenNetworkChoices = [:] }
            }
        } else {
            if !screenNetworkChoices.isEmpty { screenNetworkChoices = [:] }
            if screenNetworkChoicesUnavailable { screenNetworkChoicesUnavailable = false }
        }
        if loadState != nextLoadState { loadState = nextLoadState }
        var nextPolicy = current ?? policy
        if disconnectIntentPending {
            nextPolicy.connectionEnabled = policy.connectionEnabled
            nextPolicy.pauseUntilEpochSeconds = policy.pauseUntilEpochSeconds
        }
        if nextLoadState == .invalid { nextPolicy.connectionEnabled = false }
        if policy != nextPolicy { policy = nextPolicy }

    }
}
