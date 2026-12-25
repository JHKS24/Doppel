import Foundation

public enum MacNotificationMode: String, Codable, CaseIterable, Sendable {
    case sound
    case silent
    case off

    public var title: String {
        switch self {
        case .sound: L10n.render("소리 켜짐")
        case .silent: L10n.render("무음 알림")
        case .off: L10n.render("알림센터에 보내지 않음")
        }
    }
    public var deliversToNotificationCenter: Bool { self != .off }
    public var playsSound: Bool { self == .sound }
}

public struct NotificationDeliveryPolicy: Codable, Equatable, Sendable {
    public private(set) var mutedPackageNames: Set<String>

    public init(mutedPackageNames: some Sequence<String> = []) {
        self.mutedPackageNames = Set(mutedPackageNames.filter(AndroidPackageName.isNotificationSource))
    }

    public func allows(packageName: String) -> Bool {
        !mutedPackageNames.contains(packageName)
    }

    public mutating func setEnabled(_ enabled: Bool, packageName: String) {
        guard AndroidPackageName.isNotificationSource(packageName) else { return }
        if enabled {
            mutedPackageNames.remove(packageName)
        } else {
            mutedPackageNames.insert(packageName)
        }
    }
}
