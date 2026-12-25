import Foundation

public enum AndroidApplicationLaunchError: LocalizedError, Sendable {
    case unavailable, rejected
    public var errorDescription: String? {
        switch self {
        case .unavailable: L10n.render("이 앱의 실행 화면을 찾지 못했어요. 앱 목록을 새로고침해 주세요.")
        case .rejected: L10n.render("폰에서 앱을 열지 못했어요. 잠금과 앱 상태를 확인해 주세요.")
        }
    }
}

public struct AndroidApplication: Codable, Identifiable, Equatable, Sendable {
    public let name: String
    public let packageName: String
    public let isSystem: Bool
    public let iconRevision: String?

    public init(name: String, packageName: String, isSystem: Bool, iconRevision: String? = nil) {
        self.name = name
        self.packageName = packageName
        self.isSystem = isSystem
        self.iconRevision = iconRevision
    }

    public var id: String { packageName }
}

public struct ProductApplicationList: Codable, Sendable {
    public let applications: [AndroidApplication]
}

public enum AndroidPackageName {
    public static func isNotificationSource(_ value: String) -> Bool {
        value == "android" || isValid(value)
    }

    public static func isValid(_ value: String) -> Bool {
        guard value.contains("."), value.count <= 255 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            let asciiLetterOrDigit =
                (65...90).contains(scalar.value) || (97...122).contains(scalar.value)
                || (48...57).contains(scalar.value)
            return asciiLetterOrDigit || scalar == "." || scalar == "_"
        }
    }
}
