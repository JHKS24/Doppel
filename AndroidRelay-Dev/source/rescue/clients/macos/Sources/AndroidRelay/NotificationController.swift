import AndroidRelayCore
import Combine
import Foundation

struct NotificationSource: Identifiable, Equatable, Sendable {
    let packageName: String
    let appName: String
    let activeCount: Int
    let deviceID: String?
    let sourceProfileID: String?
    let sourceIsCurrentProfile: Bool?
    init(
        packageName: String, appName: String, activeCount: Int, deviceID: String? = nil,
        sourceProfileID: String? = nil, sourceIsCurrentProfile: Bool? = nil
    ) {
        self.packageName = packageName
        self.appName = appName
        self.activeCount = activeCount
        self.deviceID = deviceID
        self.sourceProfileID = sourceProfileID
        self.sourceIsCurrentProfile = sourceIsCurrentProfile
    }
    var customizationKey: NotificationCustomizationKey? {
        deviceID.map { .init(deviceID: $0, profileID: sourceProfileID, packageName: packageName) }
    }
    var id: String { customizationKey?.storageID ?? packageName + (sourceProfileID.map { "/" + $0 } ?? "") }
}
