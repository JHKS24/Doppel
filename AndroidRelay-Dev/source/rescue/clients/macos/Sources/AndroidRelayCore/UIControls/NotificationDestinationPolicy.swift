import Foundation

public enum NotificationDestination: String, CaseIterable, Codable, Sendable {
    case phoneOnly, macOnly, both, macOnlyWhileConnected
}

public enum NotificationReadCapability: Equatable, Sendable {
    case markAsRead
    case dismissOnly
    case unsupported
    case unknown

    public var supportsAutoRead: Bool { self == .markAsRead }
}

public struct NotificationAppPolicy: Equatable, Codable, Sendable {
    public var packageName: String
    public var destination: NotificationDestination
    public var autoRead: Bool
    public init(packageName: String, destination: NotificationDestination = .both, autoRead: Bool = false) {
        self.packageName = packageName
        self.destination = destination
        self.autoRead = autoRead
    }

    public func disablingIntegration() -> NotificationAppPolicy {
        NotificationAppPolicy(packageName: packageName, destination: .phoneOnly, autoRead: false)
    }
    public var isIntegrated: Bool { destination != .phoneOnly }
}

public struct NotificationPolicyTarget: Equatable, Sendable {
    public let deviceID: String
    public let profileID: String?
    public init(deviceID: String, profileID: String?) {
        self.deviceID = deviceID
        self.profileID = profileID
    }
}

@MainActor public protocol NotificationPolicyPort: Sendable {
    var policyTarget: NotificationPolicyTarget? { get }
    func readCapability(packageName: String) async -> NotificationReadCapability
    func reconcile(_ policy: NotificationAppPolicy) async -> NotificationPolicyApplyResult
    func applyDestination(_ policy: NotificationAppPolicy) async -> NotificationPolicyApplyResult
    func apply(_ policy: NotificationAppPolicy) async -> NotificationPolicyApplyResult
    func finishReconciling() async
}

extension NotificationPolicyPort {
    public func finishReconciling() async {}
    public var policyTarget: NotificationPolicyTarget? { nil }
    public func applyDestination(_ policy: NotificationAppPolicy) async -> NotificationPolicyApplyResult {
        await apply(policy)
    }
    public func reconcile(_ policy: NotificationAppPolicy) async -> NotificationPolicyApplyResult {
        await apply(policy)
    }
}

public enum NotificationPolicyApplyResult: Equatable, Sendable {
    case applied, pending, blocked(String)
}

public enum AutoReadPresentation: Equatable, Sendable {
    case available(isOn: Bool)
    case dismissOnly
    case unsupported
    case checking

    public init(capability: NotificationReadCapability, policy: NotificationAppPolicy) {
        switch capability {
        case .markAsRead: self = .available(isOn: policy.autoRead)
        case .dismissOnly: self = .dismissOnly
        case .unsupported: self = .unsupported
        case .unknown: self = .checking
        }
    }
}

public struct NotificationAppProfile: Equatable, Sendable {
    public enum Kind: String, Sendable { case messenger, mail }
    public let packageName: String
    public let kind: Kind
    static let known: [String: Kind] = [
        "com.kakao.talk": .messenger,
        "com.google.android.gm": .mail, "com.samsung.android.email.provider": .mail,
        "com.microsoft.office.outlook": .mail, "com.naver.android.mail": .mail,
    ]
    public static func profiles(discovered packages: [String]) -> [NotificationAppProfile] {
        packages.compactMap { package in known[package].map { NotificationAppProfile(packageName: package, kind: $0) } }
    }
}

public struct NotificationDestinationStore {
    static let key = "androidRelay.notificationPolicy.v1"
    private let defaults: UserDefaults
    public init(defaults: UserDefaults) { self.defaults = defaults }

    public func load() -> [String: NotificationAppPolicy] {
        guard let saved = defaults.dictionary(forKey: Self.key) else { return [:] }
        var result: [String: NotificationAppPolicy] = [:]
        for (package, raw) in saved {
            guard let value = raw as? [String: Any], !package.isEmpty else { continue }
            let destination =
                (value["destination"] as? String).flatMap(NotificationDestination.init(rawValue:)) ?? .both
            result[package] = NotificationAppPolicy(
                packageName: package, destination: destination,
                autoRead: value["autoRead"] as? Bool == true)
        }
        return result
    }
    public func save(_ policies: [String: NotificationAppPolicy]) {
        defaults.set(
            policies.mapValues { ["destination": $0.destination.rawValue, "autoRead": $0.autoRead] }, forKey: Self.key)
    }
}
