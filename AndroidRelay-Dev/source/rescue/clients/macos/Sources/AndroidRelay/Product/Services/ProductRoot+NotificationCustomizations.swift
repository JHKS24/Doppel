import Foundation

extension ProductRoot {
    var notificationCustomizations: NotificationCustomizationStore { collections.notificationCustomizations }
    var notificationCustomizationDeviceID: String? { pairings.main?.deviceID }
}
