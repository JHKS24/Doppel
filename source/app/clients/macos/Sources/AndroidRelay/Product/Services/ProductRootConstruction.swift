import AndroidRelayCore
import CryptoKit
import Foundation

@MainActor struct ProductRootConstruction {
    let defaults: UserDefaults
    let directory: URL
    let preferences: ProductPreferences
    let pairings: PairedDeviceStore
    let activity: ActivityCenter
    let connection: ConnectionController
    let service: ProductService
    let mirror: MirroringController
    let mobileData: MobileDataController
    let appWindows: AndroidAppWindowLauncher
    let notifications: RelayUserNotifications
    let iconStorage: any NotificationIconStorage
    let key = SymmetricKey(size: .bits256)
    let applicationConsent = MacApplicationConsentStore()
    let transferQueue = FileTransferWorkQueue()
    let cache: PreviewDiskCache
    let receipts: ReceivedFileReceiptStore
    let library: SavedPhotoLibrary

    init(
        defaults: UserDefaults, directory: URL, preferences: ProductPreferences,
        pairings: PairedDeviceStore, activity: ActivityCenter, connection: ConnectionController,
        service: ProductService, mirror: MirroringController, mobileData: MobileDataController,
        appWindows: AndroidAppWindowLauncher, notifications: RelayUserNotifications,
        iconStorage: any NotificationIconStorage
    ) {
        precondition(directory.isFileURL && directory.path != "/")
        precondition(service.sessionRole == .owner && mobileData.sessionRole == .owner)
        self.defaults = defaults
        self.directory = directory
        self.preferences = preferences
        self.pairings = pairings
        self.activity = activity
        self.connection = connection
        self.service = service
        self.mirror = mirror
        self.mobileData = mobileData
        self.appWindows = appWindows
        self.notifications = notifications
        self.iconStorage = iconStorage
        cache = PreviewDiskCache(directory: directory.appendingPathComponent("previews"))
        receipts = ReceivedFileReceiptStore(root: directory.appendingPathComponent("receipts"))
        library = SavedPhotoLibrary(directory: directory.appendingPathComponent("library"), importCameraReceipts: false)
    }

    func makeCollections() -> ProductCollections {
        let key = key
        return ProductCollections(
            service: service, notificationCenter: notifications,
            deliveryStore: NotificationDeliveryStore(defaults: defaults), notificationDefaults: defaults,
            iconStorage: iconStorage,
            replyStore: NotificationReplyStore(
                url: directory.appendingPathComponent("replies"), encryptionKey: { key }),
            notificationCustomizations: NotificationCustomizationStore(
                directory: directory.appendingPathComponent("customizations")))
    }
    func makePhone() -> ProductPhoneModel {
        let key = key
        return ProductPhoneModel(
            service: service, seenDefaults: defaults,
            messageJournal: MessageJournalStore(root: directory.appendingPathComponent("messages"), key: { key }))
    }
    func makeOfflineStore() -> OfflineContentStore {
        let key = key
        return OfflineContentStore(root: directory.appendingPathComponent("offline"), key: { key })
    }
}
