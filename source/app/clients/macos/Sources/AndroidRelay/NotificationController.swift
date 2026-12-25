import AndroidRelayCore
import Combine
import Foundation

struct NotificationSource: Identifiable, Equatable, Sendable {
    static func isWebApp(_ package: String) -> Bool {
        package.contains(".webapk.")
            || package.split(separator: ".").last?.range(
                of: #"(?i)^[a-f0-9]{16,}(?:_v[0-9]+)?$"#, options: .regularExpression) != nil
    }

    static func displayName(_ name: String, package: String) -> String {
        guard isWebApp(package), name.isEmpty || name == package || isWebApp(name) || name == "웹 앱" || name == "Web app"
        else { return name }
        return L10n.render("웹 앱")
    }

    let packageName: String
    let appName: String
    let activeCount: Int
    let deviceID: String?
    let sourceProfileID: String?
    let sourceIsCurrentProfile: Bool?
    let sourceProfileKind: String?
    let appPart: String?
    let mail: Bool
    init(
        packageName: String, appName: String, activeCount: Int, deviceID: String? = nil,
        sourceProfileID: String? = nil, sourceIsCurrentProfile: Bool? = nil, sourceProfileKind: String? = nil,
        appPart: String? = nil, mail: Bool = false
    ) {
        self.packageName = packageName
        self.appName = Self.displayName(appName, package: packageName)
        self.activeCount = activeCount
        self.sourceProfileKind = sourceProfileKind
        self.appPart = appPart
        self.mail = mail || appPart == "mail"
        self.deviceID = deviceID
        self.sourceProfileID = sourceProfileID
        self.sourceIsCurrentProfile = sourceIsCurrentProfile
    }
    init(_ item: AndroidNotificationSnapshot) {
        self.init(
            packageName: item.packageName, appName: item.appName, activeCount: 1,
            sourceProfileID: item.sourceProfileID, sourceIsCurrentProfile: item.sourceIsCurrentProfile,
            sourceProfileKind: item.sourceProfileKind, appPart: item.appPart, mail: item.category == "email")
    }
    var iconID: String? {
        if sourceIsCurrentProfile == true || (sourceProfileID == nil && sourceIsCurrentProfile == nil) {
            return packageName
        }
        return sourceProfileID.map { packageName + "@" + $0 }
    }
    func customizationKey(device: String) -> NotificationCustomizationKey {
        .init(deviceID: device, profileID: sourceProfileID, packageName: packageName)
    }
    var customizationKey: NotificationCustomizationKey? {
        deviceID.map { customizationKey(device: $0) }
    }
    var id: String { customizationKey?.storageID ?? packageName + (sourceProfileID.map { "/" + $0 } ?? "") }
}
