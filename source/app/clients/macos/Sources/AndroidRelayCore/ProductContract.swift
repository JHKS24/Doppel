import Foundation

public enum ProductFeature: String, Codable, CaseIterable, Sendable {
    case notifications, messages, calls, photos, files, clipboard, screen
    public var title: String {
        switch self {
        case .notifications: L10n.render("알림")
        case .messages: L10n.render("문자")
        case .calls: L10n.render("전화")
        case .photos: L10n.render("사진")
        case .files: L10n.render("파일")
        case .clipboard: L10n.render("클립보드")
        case .screen: L10n.render("화면")
        }
    }
    public var isBeta: Bool { self == .calls }
}
public enum ClipboardDirection: String, Codable, CaseIterable, Sendable {
    case macToPhone
    case phoneToMac

    public var title: String {
        switch self {
        case .macToPhone: L10n.render("Mac → 폰")
        case .phoneToMac: L10n.render("폰 → Mac")
        }
    }
}
public enum ProductConnectionMode: String, Codable, CaseIterable, Sendable {
    case local
    case mobileData

    public var title: String {
        switch self {
        case .local: L10n.render("USB, 같은 Wi-Fi")
        case .mobileData: L10n.render("인터넷")
        }
    }
}
public enum ProductTransportSelection: String, Codable, CaseIterable, Sendable {
    case automaticStable
    case localOnly
    case directOnly

    public var title: String {
        switch self {
        case .automaticStable: L10n.render("자동, 안정 우선")
        case .localOnly: L10n.render("로컬만")
        case .directOnly: L10n.render("인터넷만")
        }
    }
}
public enum MobileScreenProfile: String, Codable, CaseIterable, Sendable {
    case automatic
    case saver
    case balanced
    case responsive
    case quality
    case custom

    public var title: String {
        switch self {
        case .automatic: L10n.render("자동")
        case .saver: L10n.render("절약")
        case .balanced: L10n.render("균형")
        case .responsive: L10n.render("반응 우선")
        case .quality: L10n.render("고화질")
        case .custom: L10n.render("직접 설정")
        }
    }
}
public struct ProductPolicy: Codable, Equatable, Sendable {
    public var revision: Int64 = 0
    public var enabled: Set<ProductFeature> = []
    public var developer = false
    public var appearance = "system"
    public var accentColor: ProductAccentColor = .blue
    public var automaticClipboard = true
    public var automaticContentSync = true
    public var allowCellularContentSync = false
    public var allowMeteredContentSync = false
    public var clipboardMacToPhone = true
    public var clipboardPhoneToMac = true
    public var clipboardHistoryLimit = 50
    public var macNotificationMode: MacNotificationMode = .sound
    public var macNotificationOverrides: [String: MacNotificationMode] = [:]
    public var macNotificationAppNames: [String: String] = [:]
    public var connectionEnabled = true
    public var pauseUntilEpochSeconds: Double = 0
    public var automaticTransport = true
    public var connectionMode: ProductConnectionMode = .local
    public var relayServerURL = ""
    public var screenADBPort = 5_555
    public var mobileScreenProfile: MobileScreenProfile = .automatic
    public var mobileScreenTransport: MobileScreenTransport = .automatic
    public var mobileScreenMaxSize = 1_920
    public static let maximumMobileScreenBitRateMbps = 20
    public static func mobileScreenBitRate(_ megabits: Int) -> Int {
        min(max(megabits, 1), maximumMobileScreenBitRateMbps)
    }
    public var mobileScreenBitRateMbps = 12
    public var mobileScreenMaxFPS = 60
    public var mobileScreenCodec: ScrcpyVideoCodec = .h264
    public var mobileScreenAudioEnabled = false
    public var audioCaptureMode: AudioCaptureMode = .compatible
    public var scrollSensitivity = ScrcpyOptions.defaultScrollSensitivity
    public var trackpadSensitivity = ScrcpyOptions.defaultTrackpadSensitivity
    public init() {}
    public func permits(_ feature: ProductFeature) -> Bool { enabled.contains(feature) }
    public func permitsClipboard(_ direction: ClipboardDirection) -> Bool {
        guard permits(.clipboard) else { return false }
        return switch direction {
        case .macToPhone: clipboardMacToPhone
        case .phoneToMac: clipboardPhoneToMac
        }
    }
    public func permitsAutomaticClipboard(_ direction: ClipboardDirection) -> Bool {
        ClipboardDirectionGate(policy: self).permits(direction)
    }
    public func notificationMode(for packageName: String?) -> MacNotificationMode {
        packageName.flatMap { macNotificationOverrides[$0] } ?? macNotificationMode
    }
    public var connectionPermitted: Bool {
        connectionEnabled && Date().timeIntervalSince1970 >= pauseUntilEpochSeconds
    }
    public var transportSelection: ProductTransportSelection {
        get {
            if automaticTransport { return .automaticStable }
            return connectionMode == .local ? .localOnly : .directOnly
        }
        set {
            switch newValue {
            case .automaticStable:
                automaticTransport = true
            case .localOnly:
                automaticTransport = false
                connectionMode = .local
            case .directOnly:
                automaticTransport = false
                connectionMode = .mobileData
            }
        }
    }
    public mutating func applyMobileScreenProfile(_ profile: MobileScreenProfile) {
        mobileScreenProfile = profile
        switch profile {
        case .automatic:
            mobileScreenMaxSize = 1_920
            mobileScreenBitRateMbps = 12
            mobileScreenMaxFPS = 60
            mobileScreenCodec = .h264
        case .saver:
            mobileScreenMaxSize = 960
            mobileScreenBitRateMbps = 1
            mobileScreenMaxFPS = 10
            mobileScreenCodec = .h265
        case .balanced:
            mobileScreenMaxSize = 1_280
            mobileScreenBitRateMbps = 2
            mobileScreenMaxFPS = 15
            mobileScreenCodec = .h265
        case .responsive:
            mobileScreenMaxSize = 1_280
            mobileScreenBitRateMbps = 2
            mobileScreenMaxFPS = 30
            mobileScreenCodec = .h264
        case .quality:
            mobileScreenMaxSize = 1_920
            mobileScreenBitRateMbps = 20
            mobileScreenMaxFPS = 60
            mobileScreenCodec = .h264
        case .custom:
            break
        }
    }
    public var mobileScreenOptions: ScrcpyOptions {
        ScrcpyOptions(
            maxSize: mobileScreenMaxSize,
            videoBitRateMbps: mobileScreenBitRateMbps,
            maxFPS: mobileScreenMaxFPS,
            videoCodec: mobileScreenCodec,
            keepDeviceAwake: false,
            turnDeviceScreenOff: true,
            audioEnabled: mobileScreenAudioEnabled,
            keyboardMode: .uhid,
            mouseMode: .sdk,
            scrollSensitivity: scrollSensitivity,
            trackpadSensitivity: trackpadSensitivity,
            clipboardAutoSync: false,
            legacyPaste: false
        )
    }
    private enum CodingKeys: String, CodingKey {
        case revision, enabled, developer, appearance, accentColor, automaticClipboard,
            automaticContentSync, allowCellularContentSync, allowMeteredContentSync,
            clipboardMacToPhone, clipboardPhoneToMac, clipboardHistoryLimit, connectionEnabled,
            pauseUntilEpochSeconds, automaticTransport, connectionMode, relayServerURL, screenADBPort,
            mobileScreenProfile, mobileScreenMaxSize, mobileScreenBitRateMbps, mobileScreenMaxFPS,
            mobileScreenCodec, mobileScreenAudioEnabled, macNotificationMode,
            macNotificationOverrides, macNotificationAppNames, scrollSensitivity, trackpadSensitivity, audioCaptureMode,
            mobileScreenTransport
    }
    private enum LegacyCodingKeys: String, CodingKey { case mobileEndpoint }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        revision = try c.decodeIfPresent(Int64.self, forKey: .revision) ?? 0
        enabled = try c.decodeIfPresent(Set<ProductFeature>.self, forKey: .enabled) ?? []
        developer = try c.decodeIfPresent(Bool.self, forKey: .developer) ?? false
        appearance = try c.decodeIfPresent(String.self, forKey: .appearance) ?? "system"
        accentColor =
            (try c.decodeIfPresent(String.self, forKey: .accentColor)).flatMap(ProductAccentColor.init(rawValue:))
            ?? .blue
        automaticClipboard = try c.decodeIfPresent(Bool.self, forKey: .automaticClipboard) ?? true
        automaticContentSync = try c.decodeIfPresent(Bool.self, forKey: .automaticContentSync) ?? true
        allowCellularContentSync = try c.decodeIfPresent(Bool.self, forKey: .allowCellularContentSync) ?? false
        allowMeteredContentSync = try c.decodeIfPresent(Bool.self, forKey: .allowMeteredContentSync) ?? false
        clipboardMacToPhone = try c.decodeIfPresent(Bool.self, forKey: .clipboardMacToPhone) ?? true
        clipboardPhoneToMac = try c.decodeIfPresent(Bool.self, forKey: .clipboardPhoneToMac) ?? true
        let decodedHistoryLimit = try c.decodeIfPresent(Int.self, forKey: .clipboardHistoryLimit) ?? 50
        clipboardHistoryLimit = decodedHistoryLimit >= 0 ? decodedHistoryLimit : 50
        macNotificationMode = try c.decodeIfPresent(MacNotificationMode.self, forKey: .macNotificationMode) ?? .sound
        macNotificationOverrides =
            (try c.decodeIfPresent([String: MacNotificationMode].self, forKey: .macNotificationOverrides) ?? [:])
            .filter { AndroidPackageName.isNotificationSource($0.key) }
        macNotificationAppNames =
            (try c.decodeIfPresent([String: String].self, forKey: .macNotificationAppNames) ?? [:])
            .filter { AndroidPackageName.isNotificationSource($0.key) }
        connectionEnabled = try c.decodeIfPresent(Bool.self, forKey: .connectionEnabled) ?? true
        pauseUntilEpochSeconds =
            try c.decodeIfPresent(Double.self, forKey: .pauseUntilEpochSeconds) ?? 0
        automaticTransport = try c.decodeIfPresent(Bool.self, forKey: .automaticTransport) ?? true
        connectionMode = try c.decodeIfPresent(ProductConnectionMode.self, forKey: .connectionMode) ?? .local
        let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
        relayServerURL =
            try c.decodeIfPresent(String.self, forKey: .relayServerURL)
            ?? legacy.decodeIfPresent(String.self, forKey: .mobileEndpoint)
            ?? ""
        screenADBPort = try c.decodeIfPresent(Int.self, forKey: .screenADBPort) ?? 5_555
        if !(1...65_535).contains(screenADBPort) { screenADBPort = 5_555 }
        mobileScreenProfile =
            try c.decodeIfPresent(
                MobileScreenProfile.self, forKey: .mobileScreenProfile) ?? .automatic
        mobileScreenTransport =
            try c.decodeIfPresent(MobileScreenTransport.self, forKey: .mobileScreenTransport) ?? .automatic
        mobileScreenMaxSize = min(
            max(
                try c.decodeIfPresent(Int.self, forKey: .mobileScreenMaxSize) ?? 1_920, 640), 2_560)
        mobileScreenBitRateMbps = Self.mobileScreenBitRate(
            try c.decodeIfPresent(Int.self, forKey: .mobileScreenBitRateMbps) ?? 12)
        mobileScreenMaxFPS = min(
            max(
                try c.decodeIfPresent(Int.self, forKey: .mobileScreenMaxFPS) ?? 60, 5), 60)
        mobileScreenCodec =
            try c.decodeIfPresent(
                ScrcpyVideoCodec.self, forKey: .mobileScreenCodec) ?? .h264
        mobileScreenAudioEnabled =
            try c.decodeIfPresent(
                Bool.self, forKey: .mobileScreenAudioEnabled) ?? false
        audioCaptureMode = try c.decodeIfPresent(AudioCaptureMode.self, forKey: .audioCaptureMode) ?? .compatible
        scrollSensitivity = ScrcpyOptions.normalizedScrollSensitivity(
            try c.decodeIfPresent(Double.self, forKey: .scrollSensitivity)
                ?? ScrcpyOptions.defaultScrollSensitivity)
        trackpadSensitivity = ScrcpyOptions.normalizedTrackpadSensitivity(
            try c.decodeIfPresent(Double.self, forKey: .trackpadSensitivity)
                ?? ScrcpyOptions.defaultTrackpadSensitivity)
    }
}
public enum ConnectionPhase: String, Codable, Sendable {
    case searching, connecting, connected, reconnecting, disconnected, paused
    public var title: String {
        switch self {
        case .searching: L10n.render("폰을 찾는 중")
        case .connecting: L10n.render("연결 중")
        case .connected: L10n.render("연결됨")
        case .reconnecting: L10n.render("다시 연결 중")
        case .disconnected: L10n.render("연결 끊김")
        case .paused: L10n.render("연결을 잠시 멈췄어요")
        }
    }
}
public struct ProductBluetoothAudio: Codable, Equatable, Sendable {
    public struct Device: Codable, Equatable, Sendable {
        public let address: String
        public let name: String
        public let profiles: [String]
    }
    public let available: Bool
    public let devices: [Device]
    public let fieldsV2: BluetoothProfileEvidence?
    public var connectedAddresses: Set<String>? {
        available ? Set(devices.map { HandsFreeConnectionPolicy.normalizedAddress($0.address) }) : nil
    }
}
public enum ProductInternetRelayState: String, Codable, Equatable, Sendable {
    case disabled, paused, unconfigured, offline, connecting, negotiating, waiting, connected, retrying
    case authenticationRequired, unknown
    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}
public struct ProductInternetRelayStatus: Codable, Equatable, Sendable {
    public let enabled: Bool
    public let configured: Bool?
    public let state: ProductInternetRelayState
}
public struct ProductMacWallpaper: Codable, Equatable, Sendable {
    public let sessionID: String
    public let request: Int64
    public let sha256: String
    public let canClear: Bool?
}
public struct ProductStatus: Codable, Equatable, Sendable {
    public var helperInstallationID: String? = nil
    public var allowMacResume: Bool? = nil
    public var photosReady: Bool? = nil
    public var photosLimited: Bool? = nil
    public var photoLibraryRevision: Int64? = nil
    public var fileLibraryRevision: Int64? = nil
    public var featureAccess: [String: Bool]? = nil
    public var isPrimaryMac: Bool? = nil
    public var screenGuard: ScreenGuardReply? = nil
    public var appResourcesAvailable: Bool? = nil
    public let internetRelay: ProductInternetRelayStatus?
    public let actionReceiptsAvailable: Bool?
    public var contentSyncPolicy: ContentSyncPolicy? = nil
    public let callSubscriptionsAvailable: Bool?
    public var callContactEditorAvailable: Bool?
    public internal(set) var bluetoothAudio: ProductBluetoothAudio?
    public let notificationRevision: Int64?
    public var notificationListEpoch: String? = nil
    public var notificationListSequence: Int64? = nil
    public var notificationPolicyRevision: String? = nil
    public let presentationRevision: Int64?
    public var macWallpaper: ProductMacWallpaper? = nil
    public var applicationRevision: Int64? = nil
    public let mediaRevision: Int64?
    public var outgoingRevision: Int64? = nil
    public let clipboardImageRevision: Int64?
    public var clipboardRevision: Int64? = nil
    public let eventDrivenUpdates: Bool?
    public var messagesAnnounced: Bool? = nil
    public var callsAnnounced: Bool? = nil
    public let messageRevision: Int64?
    public let subscriptionsRevision: String?
    public let subscriptionsSourceEpoch: String?
    public let callRevision: Int64?
    public internal(set) var contactsRevisionV2: V2ContactsRevision?
    public let callCapabilities: CallCapabilities?
    public let dnd: String?
    public let dndControl: ProductDndState?
    public let findPhone: ProductFindPhoneState?
    public let clipboardBackground: ProductClipboardBackground?
    public let appPackage: String?
    public var appUserId: Int? = nil
    public let appVersionCode: Int64?
    public let appVersionName: String?
    public let deviceID: String
    public let name: String
    public let batteryPercent: Int?
    public let isCharging: Bool
    public var chargeCompletionEpochMilliseconds: Int64? = nil
    public let isInteractive: Bool?
    public var phoneLocked: Bool? = nil
    public var phoneOnWifi: Bool? = nil
    public var developerOptionsEnabled: Bool? = nil
    public var screenPreparation: String? = nil
    public let isMetered: Bool?
    public internal(set) var cellularUsageToday: ProductCellularUsage?
    public let network: String?
    public var networkKind: ProductNetworkKind? = nil
    public let localADBEndpoint: String?
    public var localAppEndpoints: [String]? = nil
    public var phoneHotspotAddresses: [String]? = nil
    public let phoneAdbPaired: Bool?
    public let phoneAdbReady: Bool?
    public var usbDebuggingEnabled: Bool? = nil
    public var wirelessDebuggingEnabled: Bool? = nil
    public var phoneAdbCanUserEnable: Bool? = nil
    public var debuggingBlocked: String? = nil
    public var debuggingFollowsConnection: Bool? = nil
    public let policy: [String: Bool]
    public let notificationsReady: Bool
    public let notificationListenerHealth: NotificationListenerState?
    public let notificationUpdatesPaused: Bool?
    public var phoneFilePickerRequestsSupported: Bool? = nil
    public var phoneSettingsRequestsSupported: Bool? = nil
    public var requestNoticesReady: Bool? = nil
    public var phoneFoldersSupported: Bool? = nil
    public var filePreparationSupported: Bool? = nil
    public var phoneFeatureEnableSupported: Bool? = nil
    public var groupMMSRepliesSupported: Bool? = nil
    public var chats: String? = nil
    public var messageReads: String? = nil
    public var phoneNumberIdentityCountryISO: String? = nil
    public let messagesReady: Bool
    public let sendReady: Bool
    public let callsReady: Bool
    public let contactsReady: Bool
    public internal(set) var revision: Int64
    public let protocolVersion: Int
    public let pausedUntil: Int64
    public let connected: Bool
}
extension ProductStatus {
    public func hasSameNews(as other: ProductStatus) -> Bool { withoutReadTimes == other.withoutReadTimes }
    private var withoutReadTimes: ProductStatus {
        var copy = self
        copy.macWallpaper = nil
        if notificationRevision != nil { copy.revision = 0 }
        copy.cellularUsageToday = cellularUsageToday.map {
            .init(bytes: $0.bytes, dayStartMilliseconds: $0.dayStartMilliseconds, measuredAtMilliseconds: 0)
        }
        copy.bluetoothAudio = bluetoothAudio?.withoutAges()
        copy.contactsRevisionV2 = contactsRevisionV2?.withoutReadTime
        return copy
    }
}
extension ProductBluetoothAudio {
    fileprivate func withoutAges(keepingRequest: Bool = true) -> Self {
        .init(available: available, devices: devices, fieldsV2: fieldsV2?.withoutAges(keepingRequest: keepingRequest))
    }
}
extension BluetoothProfileEvidence {
    fileprivate func withoutAges(keepingRequest: Bool) -> Self {
        .init(
            sourceEpoch: sourceEpoch, revision: revision,
            profiles: profiles.map {
                .init(profile: $0.profile, readiness: $0.readiness, ageMs: 0, connectedCount: $0.connectedCount)
            },
            diagnosis: diagnosis, externalAddresses: externalAddresses, audioAddresses: audioAddresses,
            selfPresent: selfPresent,
            requestID: keepingRequest ? requestID : nil)
    }
}
extension V2ContactsRevision {
    fileprivate var withoutReadTime: Self {
        (try? .init(
            observation: .init(
                sourceEpoch: observation.sourceEpoch, domain: observation.domain, sequence: "0",
                observedAtMs: 0, observedElapsedMs: 0, ageAtSendMs: 0, delivery: observation.delivery,
                callGeneration: observation.callGeneration), revision: revision)) ?? self
    }
}
public struct ProductCellularUsage: Codable, Equatable, Sendable {
    public let bytes: Int64
    public let dayStartMilliseconds: Int64
    public let measuredAtMilliseconds: Int64
}
public enum NotificationUpdatePolicy {
    public static func blocks(_ action: String, paused: Bool) -> Bool {
        paused
            && [
                "notifications", "notificationDetail", "notificationAction", "notification", "notificationClearAll",
                "notificationRetainedList",
            ].contains(action)
    }
}
public struct ProductFindPhoneState: Codable, Equatable, Sendable {
    public let active: Bool
    public let state: String
    public let expiresAt: Int64
    public let soundActive: Bool?
    public let vibrationActive: Bool?
    public let soundExpiresAt: Int64?
    public let vibrationExpiresAt: Int64?
}
public struct ProductDndState: Codable, Equatable, Sendable {
    public let granted: Bool
    public let mode: String
    public let actual: String
}
public enum ProductClipboardCaptureState: String, Codable, Equatable, Sendable {
    case waiting, healthy, sensitive, disabled, captureFailed = "capture_failed", imageFailed = "image_failed",
        publishFailed = "publish_failed", unknown
    public init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }
}
public struct ProductClipboardBackground: Codable, Equatable, Sendable {
    public let captureState: ProductClipboardCaptureState?
    public let lastSuccessRevision: Int64?
    public let lastSuccessAtMilliseconds: Int64?
    public let nativeSupported: Bool?
    public let native: Bool?
    public let phoneOwnedStartSupported: Bool?
    public let owner: String?
    public let standalonePaired: Bool?
    public let standaloneState: String?
    public let active: Bool
    public let binding: Bool
    public let failed: Bool
    public let server: Bool
    public let authorized: Bool
}
extension String {
    package var baseMIMEType: String {
        guard
            utf8.contains(where: { byte in
                byte <= UInt8(ascii: " ") || byte == UInt8(ascii: ";")
                    || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
            })
        else { return self }
        return prefix { $0 != ";" }.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    package var isPhotoOrVideoMIMEType: Bool {
        let type = baseMIMEType
        return type.hasPrefix("image/") || type.hasPrefix("video/")
    }
}

public struct ProductFile: Codable, Equatable, Identifiable, Sendable {
    public var oneTimeSensitive: Bool? = nil
    public let id: String
    public let name: String
    public let size: Int64
    public let sha256: String
    public let mime: String
    public var createdAtMacMilliseconds: Int64? = nil

    public init(id: String, name: String, size: Int64, sha256: String, mime: String) {
        self.id = id
        self.name = name
        self.size = size
        self.sha256 = sha256
        self.mime = mime
    }
}
public struct ProductFiles: Codable, Sendable { public let files: [ProductFile] }
public struct ProductClipboardImageOffer: Codable, Sendable { public let image: ProductFile? }
public enum ProductRecentKind: String, Codable, Sendable { case photos, files }
public enum ProductRecentRange: RawRepresentable, Codable, Hashable, Sendable {
    case thirtyDays, all
    case dates(from: Int64, to: Int64)
    public static let fixed: [Self] = [.thirtyDays, .all]
    public static let datesPhoneVersion = 304

    public init?(rawValue: String) {
        switch rawValue {
        case "30d": self = .thirtyDays
        case "all": self = .all
        default:
            let ends = rawValue.split(separator: "-", omittingEmptySubsequences: false).map { Int64($0) }
            guard ends.count == 2, let from = ends[0], let to = ends[1], from >= 0, from <= to else { return nil }
            self = .dates(from: from, to: to)
        }
    }

    public init(from first: Date, to last: Date, calendar: Calendar = .current) {
        let start = calendar.startOfDay(for: min(first, last))
        let end = calendar.startOfDay(for: max(first, last))
        let next = calendar.date(byAdding: .day, value: 1, to: end) ?? end.addingTimeInterval(86_400)
        self = .dates(
            from: max(0, Int64(start.timeIntervalSince1970 * 1_000)),
            to: max(0, Int64(next.timeIntervalSince1970 * 1_000) - 1))
    }

    public var rawValue: String {
        switch self {
        case .thirtyDays: "30d"
        case .all: "all"
        case .dates(let from, let to): "\(from)-\(to)"
        }
    }

    public var days: (first: Date, last: Date)? {
        guard case .dates(let from, let to) = self else { return nil }
        return (Date(timeIntervalSince1970: Double(from) / 1_000), Date(timeIntervalSince1970: Double(to) / 1_000))
    }

    public var title: String {
        switch self {
        case .thirtyDays: return L10n.render("최근 30일")
        case .all: return L10n.render("전체")
        case .dates:
            guard let days else { return "" }
            let formatter = DateIntervalFormatter()
            formatter.locale = L10n.language.locale
            let year = Calendar.current.component(.year, from: Date())
            let thisYear = [days.first, days.last].allSatisfy { Calendar.current.component(.year, from: $0) == year }
            formatter.dateTemplate = thisYear ? "MMMd" : "yMMMd"
            return formatter.string(from: days.first, to: days.last)
        }
    }
}
public enum ProductRecentSort: String, CaseIterable, Codable, Sendable {
    case modified, name, created
    public var title: String {
        switch self {
        case .modified: L10n.render("수정 날짜")
        case .name: L10n.render("이름")
        case .created: L10n.render("생성 날짜")
        }
    }
}
public struct ProductPreviewBatch: Codable, Sendable { public let entries: [ProductPreviewEntry] }
public struct ProductPreviewEntry: Codable, Sendable {
    public var iconRevision: String? = nil
    public let id: String
    public let data: Data?
    public let mime: String?
    public let error: String?
}
public struct ProductRecentItem: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let size: Int64
    public let mime: String
    public let modifiedAtMilliseconds: Int64
    public let folder: String?
    public var createdAtMilliseconds: Int64? = nil
    public var isDirectory: Bool { mime.baseMIMEType == "vnd.android.document/directory" }
}
public struct ProductRecentPage: Codable, Equatable, Sendable {
    public var pagingAvailable: Bool? = nil
    public let items: [ProductRecentItem]
    public let range: String
    public let access: String
    public let hasMore: Bool
    public let nextOffset: Int
    public let totalCount: Int?
    public init(
        items: [ProductRecentItem], range: String, access: String,
        hasMore: Bool, nextOffset: Int, totalCount: Int? = nil
    ) {
        self.items = items
        self.range = range
        self.access = access
        self.hasMore = hasMore
        self.nextOffset = nextOffset
        self.totalCount = totalCount
    }
}
public struct ProductContact: Codable, Equatable, Identifiable, Sendable {
    public var phoneNumberIdentity: V2PhoneNumberIdentity? = nil
    public let id: String
    public let name: String
    public let number: String
    public let starred: Bool?
}
public struct ProductContacts: Codable, Sendable {
    public let granted: Bool
    public let contacts: [ProductContact]
    public let nextOffset: Int?
    public let snapshotRevision: String?
}
public struct ProductSubscription: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let name: String
    public let slot: Int
}
public struct ProductSubscriptions: Codable, Sendable {
    public let permissionGranted: Bool
    public let revision: String?
    public let defaultID: Int
    public let subscriptions: [ProductSubscription]
}
public struct ProductContactProfile: Codable, Sendable {
    public let name: String?
    public let photo: Data?
}
public struct ProductCallState: Codable, Equatable, Sendable {
    public var phoneNumberIdentity: V2PhoneNumberIdentity? = nil
    public enum State: String, Codable, Sendable {
        case idle, ringing, active, unavailable
    }
    public let state: State
    public let controlReady: Bool
    public let dialReady: Bool?
    public let incomingNumber: String?
    public let fieldsV2: V2CallFields?
    public let sourceEpoch: String?
    public private(set) var bluetoothAudio: ProductBluetoothAudio?
    public func hasSameNews(as other: Self) -> Bool {
        guard bluetoothAudio?.fieldsV2?.isFresh == other.bluetoothAudio?.fieldsV2?.isFresh else { return false }
        var left = self
        var right = other
        left.bluetoothAudio = bluetoothAudio?.withoutAges(keepingRequest: false)
        right.bluetoothAudio = other.bluetoothAudio?.withoutAges(keepingRequest: false)
        return left == right
    }
    public var identity: CallIdentity? {
        guard let sourceEpoch, let fieldsV2 else { return nil }
        return CallIdentity(sourceEpoch: sourceEpoch, generation: fieldsV2.generation)
    }
    public var disposition: V2CallDisposition { fieldsV2?.disposition ?? (isRinging ? .ringing : .unknown) }
    public init(
        state: State, controlReady: Bool, incomingNumber: String? = nil, dialReady: Bool? = nil,
        fieldsV2: V2CallFields? = nil, sourceEpoch: String? = nil, bluetoothAudio: ProductBluetoothAudio? = nil
    ) {
        self.state = state
        self.controlReady = controlReady
        self.dialReady = dialReady
        self.incomingNumber = incomingNumber
        self.fieldsV2 = fieldsV2
        self.sourceEpoch = sourceEpoch
        self.bluetoothAudio = bluetoothAudio
    }
    public var isRinging: Bool { state == .ringing }
}
public struct ProductIcon: Codable, Sendable {
    public let png: Data
    public let packageName: String
}
public struct ProductChunk: Codable, Sendable {
    public let data: Data
    public let sha256: String
    public let offset: Int64
}
public struct ProductReceipt: Codable, Sendable {
    public var clipboardOutcome: V2ClipboardOutcome? = nil
    public let id: String
    public let offset: Int64
    public let state: String
}
public struct ProductClipboard: Codable, Sendable {
    public var oneTimeSensitive: Bool? = nil
    public let text: String
    public let revision: Int64
    public let state: String?
    public var outcome: V2ClipboardOutcome? = nil
    public var rejectionReason: V2ErrorCode? = nil
    public var requestID: String? = nil
    public var createdAtMilliseconds: Int64? = nil
    public var createdAtMacMilliseconds: Int64? = nil
}
public struct ProductRecentThumbnail: Codable, Sendable {
    public let id: String
    public let mime: String
    public let data: Data
}
public struct ProductMedia: Codable, Identifiable, Sendable {
    public let id: String
    public let packageName: String
    public let appName: String?
    public let title: String
    public let artist: String
    public var playing: Bool
    public let actions: Int64
    public var positionMilliseconds: Int64?
    public let durationMilliseconds: Int64?
    public var playbackSpeed: Double?
    public var sampleElapsedMilliseconds: Int64? = nil
    public let trackChangeCount: Int64?
    public let artworkRevision: String?

    public struct TrackKey: Hashable, Sendable {
        let sessionID: String
        let title: String
        let artist: String
    }
    public struct ArtworkTrackKey: Hashable, Sendable {
        let sessionID: String
        let title: String
        let artist: String
    }
    public struct ArtworkKey: Hashable, Sendable {
        public let track: ArtworkTrackKey
        let revision: String?
    }
    public var trackKey: TrackKey {
        TrackKey(sessionID: id, title: title, artist: artist)
    }
    public var artworkTrackKey: ArtworkTrackKey { ArtworkTrackKey(sessionID: id, title: title, artist: artist) }
    public var artworkKey: ArtworkKey { ArtworkKey(track: artworkTrackKey, revision: artworkRevision) }
    public func hasSameTimelineSample(as other: Self) -> Bool {
        trackKey == other.trackKey && playing == other.playing && positionMilliseconds == other.positionMilliseconds
            && playbackSpeed == other.playbackSpeed && sampleElapsedMilliseconds == other.sampleElapsedMilliseconds
            && durationMilliseconds == other.durationMilliseconds
    }
}
public struct ProductMediaList: Codable, Sendable {
    public let granted: Bool
    public let sessions: [ProductMedia]
}
public struct ProductMediaArtwork: Codable, Sendable {
    public let id: String
    public let png: Data
}
public struct ProductReadEvidence: Codable, Sendable {
    public let observation: V2Observation
    public let decision: V2ObservationDecision?
    public let receivedAt: TimeInterval
    public static let decoderKey = CodingUserInfoKey(rawValue: "AndroidRelay.productReadEvidence")!
    public init(observation: V2Observation, decision: V2ObservationDecision?, receivedAt: TimeInterval) throws {
        try observation.validate()
        guard receivedAt.isFinite, receivedAt >= 0,
            decision == nil || decision == .applyFresh || decision == .applyStale
        else { throw V2Error.invalid }
        self.observation = observation
        self.decision = decision
        self.receivedAt = receivedAt
    }
    private enum CodingKeys: String, CodingKey { case observation, decision, receivedAt }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try c.decodeIfPresent(String.self, forKey: .decision)
        guard raw == nil || raw == "fresh" || raw == "stale" else { throw V2Error.invalid }
        try self.init(
            observation: c.decode(V2Observation.self, forKey: .observation),
            decision: raw.map { $0 == "fresh" ? .applyFresh : .applyStale },
            receivedAt: c.decode(TimeInterval.self, forKey: .receivedAt))
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(observation, forKey: .observation)
        try c.encode(receivedAt, forKey: .receivedAt)
        try c.encodeIfPresent(decision.map { $0 == .applyFresh ? "fresh" : "stale" }, forKey: .decision)
    }
}

public struct ObservedProductRead<Value: Decodable & Sendable>: Decodable, Sendable {
    public let value: Value
    public let evidence: ProductReadEvidence?
    public init(from decoder: Decoder) throws {
        value = try Value(from: decoder)
        evidence = decoder.userInfo[ProductReadEvidence.decoderKey] as? ProductReadEvidence
    }
}

public struct ProductReply: Codable, Sendable {
    public var refusalReason: ProductRefusalReason? = nil
    public var readEvidence: ProductReadEvidence? = nil
    public let ok: Bool
    public let error: String?
    public let data: Data?
    public init(
        refusalReason: ProductRefusalReason? = nil, ok: Bool, error: String?, data: Data?,
        readEvidence: ProductReadEvidence? = nil
    ) {
        self.refusalReason = refusalReason
        self.ok = ok
        self.error = error
        self.data = data
        self.readEvidence = readEvidence
    }
    private enum CodingKeys: String, CodingKey { case refusalReason, ok, error, data, readEvidence }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decode(Bool.self, forKey: .ok)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        data = try c.decodeIfPresent(Data.self, forKey: .data)
        let attributed = try c.contains(.refusalReason) && !c.decodeNil(forKey: .refusalReason)
        guard !ok || !attributed else { throw V2Error.invalid }
        refusalReason =
            attributed ? ((try? c.decode(ProductRefusalReason.self, forKey: .refusalReason)) ?? .other) : nil
        readEvidence = try c.decodeIfPresent(ProductReadEvidence.self, forKey: .readEvidence)
        guard ok || readEvidence == nil else { throw V2Error.invalid }
    }
    public func decode<T: Decodable>(
        _ type: T.Type, clipboardAction: String? = nil,
        phoneClockOffset: Int64? = nil
    ) throws -> T {
        guard ok, let data else {
            if let refusalReason {
                RequestFailureContext.current?.mark(refusalReason)
            } else if error == "busy" {
                RequestFailureContext.current?.mark(.unknownBusy)
            } else if error == "expired" {
                RequestFailureContext.current?.mark(.expired)
            }
            throw ProductError.remote(error ?? "unavailable")
        }
        let decoded =
            try clipboardAction.map {
                try ClipboardClockCalibration.productPayload(data, action: $0, offset: phoneClockOffset)
            } ?? data
        let decoder = JSONDecoder()
        if let readEvidence { decoder.userInfo[ProductReadEvidence.decoderKey] = readEvidence }
        return try decoder.decode(type, from: decoded)
    }
}
public struct ProductRequest: Codable, Sendable {
    public let action: String
    public let parameters: [String: String]
    public let target: String
    public let expiry: Int64
    public var transportRequestID: String? = nil
    private enum CodingKeys: String, CodingKey { case action, parameters, target, expiry }
    public init(action: String, parameters: [String: String] = [:], target: String, transportRequestID: String? = nil) {
        self.action = action
        self.parameters = parameters
        self.target = target
        self.transportRequestID = transportRequestID
        expiry = Int64(Date().timeIntervalSince1970 * 1000) + 120_000
    }
    private init(action: String, parameters: [String: String], target: String, expiry: Int64) {
        self.action = action
        self.parameters = parameters
        self.target = target
        self.expiry = expiry
    }
    public func withClockOffset(_ milliseconds: Int64) -> ProductRequest {
        let (translated, overflow) = expiry.addingReportingOverflow(milliseconds)
        var result = ProductRequest(
            action: action, parameters: Self.calibratedClipboardParameters(parameters, offset: milliseconds),
            target: target, expiry: overflow ? expiry : translated)
        result.transportRequestID = transportRequestID
        return result
    }
    static func calibratedClipboardParameters(_ original: [String: String], offset: Int64) -> [String: String] {
        var result = original
        if let raw = result.removeValue(forKey: "observedAtMacMilliseconds"), let observed = Int64(raw) {
            let (phoneTime, overflow) = observed.addingReportingOverflow(offset)
            if !overflow { result["observedAtMilliseconds"] = String(phoneTime) }
        }
        return result
    }
}
public enum ProductError: LocalizedError, Sendable {
    case remote(String)
    case changedDevice, notConnected, invalidFile, hashMismatch
    public var errorDescription: String? {
        switch self {
        case .changedDevice: L10n.render("폰이 바뀌어 작업을 멈췄어요. 원래 폰을 선택한 뒤 다시 시도해 주세요.")
        case .notConnected: L10n.render("폰 연결이 끊겼어요. 다시 연결한 뒤 시도하세요.")
        case .invalidFile: L10n.render("파일을 읽지 못했어요. 이름과 접근 권한을 확인한 뒤 다시 선택하세요.")
        case .hashMismatch: L10n.render("파일 확인에 실패했어요. 원본을 다시 선택해 보내세요.")
        case .remote(let code):
            switch code {
            case "disabled": L10n.render("기능이 꺼져 있어요. 두 기기의 설정에서 켠 뒤 다시 시도해 주세요.")
            case "permission": L10n.render("폰의 권한이 꺼져 있어요. 폰 설정에서 허용한 뒤 다시 시도하세요.")
            case "dial_permission": L10n.render("폰에서 전화 걸기 권한을 허용해 주세요")
            case "emergency_unsupported": L10n.render("긴급 전화는 폰에서 직접 걸어 주세요")
            case "call_in_progress": L10n.render("통화 중에는 새로 걸 수 없어요")
            case "invalid_number": L10n.render("전화번호 형식을 확인해 주세요")
            case "stale_call": L10n.render("통화가 바뀌어 요청을 실행하지 않았어요")
            case "paused": L10n.render("폰에서 연결을 잠시 멈췄어요. 폰에서 다시 연결해 주세요.")
            case "notifications_paused_cellular": L10n.render("이동통신망에서 알림 업데이트 멈춤")
            case "space": L10n.render("저장 공간이 부족해요. 공간을 확보한 뒤 다시 시도하세요.")
            case "sim": L10n.render("문자를 보낼 SIM을 선택하거나 폰의 기본 문자 회선을 설정하세요.")
            case "size": L10n.render("내용이 너무 커서 처리하지 못했어요.")
            case "folder_permission_lost": L10n.render("이 폴더에 접근할 권한이 없어졌어요. 폰에서 폴더를 다시 선택해 주세요.")
            case "folder_missing": L10n.render("선택한 폴더를 찾을 수 없어요. 폰에서 폴더를 다시 선택해 주세요.")
            case "folder_provider_error": L10n.render("폰에서 폴더를 읽지 못했어요. 다시 시도해 주세요.")
            case "stale_action": L10n.render("알림이 갱신되었어요. 새 알림에서 다시 시도하세요.")
            case "unsupported": L10n.render("이 앱이나 기기에서 해당 동작을 지원하지 않아요. 폰 앱에서 진행해 주세요.")
            case "identity": L10n.render("폰을 확인하지 못했어요. 다시 연결한 뒤 시도해 주세요.")
            case "storage", "clipboard_storage_failed": L10n.render("폰에 저장하지 못했어요. 폰 저장 공간을 확인해 주세요.")
            case "clipboard_write_unverified": L10n.render("폰 클립보드에 적용됐는지 확인하지 못했어요")
            default: L10n.render("요청을 처리하지 못했어요. 연결과 권한을 확인한 뒤 다시 시도해 주세요.")
            }
        }
    }
}

public struct ProductPolicyRevoked: LocalizedError, Sendable {
    public init() {}
    public var errorDescription: String? { ProductError.remote("disabled").localizedDescription }
}
