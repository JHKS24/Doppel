import AndroidRelayCore
import AppKit
import Combine
import Foundation
import SwiftUI

@MainActor public final class ProductRoot: ObservableObject {
    let preferences: ProductPreferences
    private let startsBackgroundWork: Bool
    private let productDefaults: UserDefaults
    private let mirrorChromeStore: MirrorChromeStore
    lazy var loginItem = LoginItemController()
    lazy var uiControls = RelayUIControlsHub(
        defaults: productDefaults, chromeStore: mirrorChromeStore,
        controlPort: phoneControl, notificationPort: notificationPolicy,
        bulkFeatures: { [weak self] in
            guard let self else { return [] }
            return ProductBulkEnableFeatures.make(
                preferences: preferences, service: service,
                macNotificationsReady: { [weak self] in
                    self.map { $0.localStatusNotifications.authorization == .enabled }
                })
        })
    lazy var enableAll: EnableAllFlow = makeEnableAllFlow()
    lazy var phoneControl = PhoneControlCoordinator(service: service, audio: audio)
    lazy var doppConversation = DoppConversationLink(accounts: .shared, native: .shared)
    private let notificationArchive = NotificationArchiveStore()
    lazy var notificationPolicy = ProductNotificationPolicyCoordinator(
        collections: collections, service: service, archive: notificationArchive)
    lazy var doppAgent = DoppAgent(
        archive: notificationArchive,
        ready: { [weak self] in
            guard let self else { return false }
            return service.isConnected && service.allows(.notifications) && !service.notificationUpdatesPaused
                && !collections.notificationsAreStale
        },
        visible: { [weak self] item, device in self?.collections.canShowDoppNotice(item, device: device) == true },
        alert: { [weak self] id, body in
            await self?.localStatusNotifications.postStatus(title: "Dopp", body: body, audible: false, statusID: id)
                == true
        },
        clear: { [weak self] item, device in
            await self?.collections.dismissDoppNotice(item, device: device) == true
        },
        summarize: { try await AIConnections.shared.summarize(account: $0, format: $1, items: $2) },
        announce: { [weak self] id, title, body in
            guard let self else { return }
            _ = await localStatusNotifications.postStatus(
                title: title, body: body, audible: false,
                statusID: "dopp.auto." + (id?.uuidString ?? "digest"),
                category: id == nil ? nil : RelayUserNotifications.doppAutoCategory)
            DoppVoice.shared.say(
                title + "\n" + body, busy: [ProductCallState.State.ringing, .active].contains(phone.callState.state))
        },
        waiting: { [weak self] entry in
            self?.collections.notifications.contains { DoppNotice.fingerprint($0) == entry.source } == true
        })
    lazy var sensitiveCodes = SensitiveCodesAccess(
        service: service, defaults: productDefaults,
        phone: { [weak self] in
            guard let self, pairings.isLoaded, pairings.problem == nil else { return .init(loaded: false, id: nil) }
            return .init(loaded: true, id: pairings.main?.deviceID)
        },
        phoneChanges: pairings.$value.map { _ in () }.merge(with: pairings.$isLoaded.map { _ in () })
            .eraseToAnyPublisher(),
        refreshed: { [weak self] in await self?.collections.refreshNotifications() },
        announce: { [weak self] body in
            _ = await self?.localStatusNotifications.postStatus(
                title: ProductName.app, body: body, audible: false,
                statusID: "notifications.codes.allowed")
        })
    lazy var doppPhone = DoppPhoneSync(
        agent: doppAgent, settings: doppAgent.autoSettings,
        route: { [weak self] in self?.service.doppPhoneRoute ?? self?.mobileData.doppPhoneRoute },
        connected: { [weak self] in self.map { $0.service.isConnected || $0.mobileData.state.isConnected } == true })
    var unlockRecordings = MirrorLabUnlockOwner.shared
    lazy var recordedUnlock: any RecordedUnlockPort = makeRecordedUnlock()
    lazy var keyboardLanguageSync = makeKeyboardLanguageSync()
    private var keyboardSourceObserver: MacKeyboardSourceObserver?
    public private(set) lazy var startup = StartupController.shared
    let pairings: PairedDeviceStore
    let service: ProductService
    let activity: ActivityCenter
    let connection: ConnectionController
    let mirror: MirroringController
    let audio: AudioSharingController
    let companionUpdate: CompanionUpdateController
    public let appUpdate: AppUpdateController
    let deviceSetup: DeviceSetupController
    let appWindows: AndroidAppWindowLauncher
    let collections: ProductCollections
    let savedPhotos: SavedPhotoLibrary
    let recentContent: RecentContentController
    let phone: ProductPhoneModel
    lazy var contentSyncSettings = ContentSyncSettingsCoordinator(
        request: { [weak self] device, parameters in
            guard let self, pairings.main?.deviceID == device, pairings.main?.cleanupPending != true else {
                throw ProductError.changedDevice
            }
            return try await service.request("contentSyncSettings", parameters: parameters, target: device)
        },
        importPolicy: { [weak self] policy, pending in
            self?.preferences.importContentSyncPolicy(policy, pending: pending)
        },
        stateChanged: { [weak self] state in
            self?.contentSyncSettingsStatus = Self.contentSyncStatusText(state)
            self?.contentSyncSettingsState = state
        })
    @Published var contentSyncSettingsStatus = ""
    @Published var contentSyncSettingsState = ContentSyncSettingsCoordinator.State.synchronized
    let offlineContentStore: OfflineContentStore
    @Published var isUpdatingOfflineContent = false
    @Published var offlineContentStatus = ""
    @Published var lastOfflineUpdate: Date?
    let offlineContentRecovery = OfflineContentRecoveryCoordinator()
    var offlineContentEpoch = UUID()
    var offlineContentHydratedDevice: String?
    var offlineContentSyncKey: String?
    var offlineContentSyncTask: Task<Void, Never>?
    var offlineContentWriteTask: Task<Void, Never>?
    var pendingOfflineWrites: [(device: String, change: OfflineContentChange)] = []
    var offlineContentPolicyWasAllowed = false
    var offlineContentManualPending = false
    var offlineContentRetryAfter = Date.distantPast
    var offlineContentStorageFailed = false
    var offlineCatalogUpdateAt = Date.distantPast
    @Published var clipboardHistory: ClipboardHistoryStore
    var clipboardDeviceStores: [String: ClipboardHistoryStore] = [:]
    let transferQueue: FileTransferWorkQueue
    let receivedFileReceipts: ReceivedFileReceiptStore
    lazy var receiptCleanupParticipant = ReceiptCleanupParticipant(
        store: receivedFileReceipts,
        library: savedPhotos, resolve: { [weak self] request in self?.cleanupIdentity(for: request) })
    @Published var bluetooth: BluetoothCallController?
    var callAudioOwner: CallAudioOwnerIPC?
    @Published var callAudioOwnerUnavailable = false
    let sharing: DirectSharingController?
    let mobileData: MobileDataController
    let macControlServices: MacControlServices
    let macPermissionRequests: PermissionRequestInbox
    var phonePermissionRequests: PhonePermissionRequestController { service.phonePermissionRequests }
    let applicationConsent: MacApplicationConsentStore
    lazy var keychainRecovery = CloneKeychainMigrationController(refreshed: { [weak self] scope in
        guard let self else { throw CancellationError() }
        try await Task.detached { try RelayConfigurationKeychain().verifyMigratedAccess(scope: scope) }.value
        if scope == .applicationConsent {
            let store = self.applicationConsent
            try await Task.detached { try store.reloadAfterExplicitRecovery() }.value
        }
        if scope == .pairings { await self.pairings.load() }
    })
    let localStatusNotifications: RelayUserNotifications
    let operationalStatusProducer: MacOperationalStatusProducer
    lazy var internetFiles = InternetFileTransferService { [weak self] target, feature in
        guard let self else { throw ProductError.notConnected }
        return try await mobileData.queuedFileTransfer(target: target, feature: feature)
    }
    lazy var guidePreferences = GuidePreferences()
    lazy var tunnelGuide = GuideCoordinator(
        source: TunnelSetupGuide(
            installHost: { [weak self] in await self?.relayEnrollment.installHost(tunnel: $0) ?? false },
            setAddress: { [weak self] in self?.setInitialInternetAddress($0) },
            addressDelivery: { [weak self] in self?.mobileData.internetAddressDelivery ?? .noPhone },
            sendAddress: { [weak self] in
                await self?.mobileData.pairUsingLocalConnection(serial: $0, updatingInternetAddress: true) ?? false
            },
            fallbackHostname: { [weak self] in self?.preferences.policy.relayServerURL }),
        preferences: guidePreferences, presenter: GuideOverlayPresenter(preferences: preferences))
    lazy var tailscaleGuide = GuideCoordinator(
        source: TailscaleSetupGuide(
            installHost: { [weak self] in await self?.relayEnrollment.installHost(tunnel: $0) ?? false },
            setAddress: { [weak self] in self?.setInitialInternetAddress($0) },
            addressDelivery: { [weak self] in self?.mobileData.internetAddressDelivery ?? .noPhone },
            sendAddress: { [weak self] in
                await self?.mobileData.pairUsingLocalConnection(serial: $0, updatingInternetAddress: true) ?? false
            }),
        preferences: guidePreferences, presenter: GuideOverlayPresenter(preferences: preferences))
    lazy var relayEnrollment = RelayEnrollmentController(
        clearAddress: { [weak self] in self?.preferences.setRelayServerURL("") },
        configure: { [weak self] origin, key, client in
            guard let self else { throw RelayAdmissionError.setupRequired }
            try configureRelayEnrollment(origin: origin, admissionKey: key, client: client)
        }, invalidate: { [weak self] state in self?.mobileData.invalidateRelayEnrollment(state) })
    private func setInitialInternetAddress(_ address: String) {
        if preferences.policy.relayServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            preferences.setRelayServerURL(address)
        }
    }
    let isPhone: Bool
    @Published var phoneSection = "최근 통화"
    @Published var isWakingPhone = false
    public var quickAction: (() -> Void)?
    var quickAccess: QuickAccess?
    lazy var externalPhoneLinks = ExternalPhoneLinks(
        model: phone,
        identity: { [weak self] in self?.pairings.main?.id },
        presentDial: { [weak self] in self?.showQuickAccess(query: $0) },
        presentMessage: { [weak self] in self?.showMainSection(.messages) })
    private var phoneWindow: NSWindow?
    var subscriptions = Set<AnyCancellable>()
    var sharedReceiving = Set<String>()
    var sharedPending = 0
    var sharedSaved: [URL] = []
    var mirrorLinkTick: Task<Void, Never>?
    lazy var phoneHoldLift = PhoneHoldLift(service: service, connection: connection)
    let incomingCallPanel = IncomingCallPanelController()
    var incomingProfileKey: String?
    var incomingProfile: ProductContactProfile?
    var incomingProfileTask: Task<Void, Never>?
    private var previewWarmTask: Task<Void, Never>?
    private var previewConnectionKey: String?
    private var callMonitor: Task<Void, Never>?
    var clipboardMonitor: Task<Void, Never>?
    var clipboardGate = ClipboardAutomationGate()
    var historyObservedChangeCount: Int?
    let backgroundClipboard = BackgroundClipboardController()
    @Published var imageClipboard: ImageClipboardController?
    var pendingAutomaticClipboard: String?
    var pendingClipboardAt = Date.distantPast
    var nextClipboardSend = Date.distantPast
    var clipboardSendAttempts = 0
    var nextAutomaticClipboardReceive = Date.distantPast
    var clipboardReceiveRevisionGate = ClipboardReceiveRevisionGate()
    var clipboardReceiveBaselineDeviceID: String?
    var clipboardReceiveWasEnabled = false
    var clipboardSendPolicyEnabled = false
    var clipboardReceivePolicyEnabled = false
    lazy var shellWork = ShellWorkScheduler(
        recover: { [weak self] in
            guard let self else { return false }
            await recoverScreens()
            return needsShellRecovery
        },
        retire: { [weak self] in
            guard let self else { return }
            await mobileData.reconcileIdleResources(
                otherWorkActive: audio.isRequested
                    || companionUpdate.isRunning || phone.callState.state != .idle)
        })
    let receiveFolderSettings = ReceiveFolderSettings()
    let developerADBScreenResolver = DeveloperADBScreenResolver()
    let developerScreenReleaseBarrier = DeveloperScreenReleaseBarrier()
    var screenGeneration = UUID()
    private(set) var pathManagers: [String: PathManager] = [:]
    let screenRestoration: ScreenRestorationIntentStore
    var screenRestorationScope: ScreenRestorationIntentStore.Scope?
    var restoringScreenIntent = false
    var screenIntentSaveDeferred = false
    var transportHandoffPending = false
    let screenAttemptState = ScreenRecoveryAttempt()
    var screenAttempt: Task<Void, Never>? {
        get { screenAttemptState.task }
        set { screenAttemptState.task = newValue }
    }
    var screenAttemptID: UUID {
        get { screenAttemptState.id }
        set { screenAttemptState.id = newValue }
    }
    var nextScreenAttempt = Date.distantPast
    let applicationLaunchAttempts = ApplicationLaunchAttempts()
    var pendingScreenApplication: (id: UUID, package: String, deviceID: String, activate: Bool)?
    var mainEpoch = UUID()
    let deviceRemoval: DeviceRemovalCoordinator
    @Published var cleanupRecords: [DeviceRemovalCoordinator.Record] = []
    @Published var missingCleanupOwners = DeviceRemovalCoordinator.requiredOwners
    @Published var cleanupActionFailure: DeviceCleanupActionFailure?
    var cleanupStorageFailed: Bool { cleanupActionFailure == .storage }
    var cleanupConfigured = false
    @Published var cleanupInitializing = false
    let cleanupInitialization = DeviceCleanupInitialization()
    @Published var previewCacheMaintenanceFailed = false
    let previewCacheMaintenance: PreviewCacheMaintenanceController
    var previewCacheMaintenanceFailure: CleanupFailure? { previewCacheMaintenance.failure }
    private var installerCleanupRouteKey: String?
    lazy var phoneUtilities = PhoneUtilities(
        find: { [weak self] action, mode in
            guard let self else { throw ProductError.notConnected }
            return try await service.request(action, parameters: ["mode": mode.rawValue])
        },
        dnd: { [weak self] mode in
            guard let self else { throw ProductError.notConnected }
            return try await service.request(
                mode == nil ? "dndState" : "setDnd", parameters: mode.map { ["mode": $0.rawValue] } ?? [:])
        })

    @Published private(set) var helper: HelperController?
    @Published private(set) var helperFailure: HelperError?

    func reconcileCompanionUpdate() {
        guard startsBackgroundWork, !isPhone else { return }
        companionUpdate.reconcileConnectedPhone()
    }

    public convenience init(phone: Bool = false, inputArbiter: MacPhysicalInputArbiter = MacPhysicalInputArbiter()) {
        self.init(phone: phone, inputArbiter: inputArbiter, construction: nil)
    }

    convenience init(isolated construction: ProductRootConstruction) {
        self.init(phone: false, inputArbiter: MacPhysicalInputArbiter(), construction: construction)
    }

    private init(phone: Bool, inputArbiter: MacPhysicalInputArbiter, construction: ProductRootConstruction?) {
        let startsBackgroundWork = construction == nil
        self.startsBackgroundWork = startsBackgroundWork
        productDefaults =
            construction?.defaults ?? UserDefaults(
                suiteName: RelayIdentity.current.scoped("local.androidrelay.product")) ?? .standard
        appUpdate = AppUpdateController(defaults: productDefaults)
        mirrorChromeStore = construction == nil ? .shared() : MirrorChromeStore(defaults: productDefaults)
        screenRestoration = ScreenRestorationIntentStore(defaults: productDefaults)
        offlineContentStore = construction?.makeOfflineStore() ?? OfflineContentStore.production()
        transferQueue = construction?.transferQueue ?? FileTransferWorkQueue.shared
        receivedFileReceipts = construction?.receipts ?? ReceivedFileReceiptStore()
        previewCacheMaintenance =
            construction.map { PreviewCacheMaintenanceController(cache: $0.cache) }
            ?? PreviewCacheMaintenanceController()
        deviceRemoval = DeviceRemovalCoordinator(
            journalURL: construction?.directory.appendingPathComponent("removal.json")
                ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appending(path: "\(RelayIdentity.current.storageName)/Runtime/device-removal-v1.json"))
        if startsBackgroundWork { ProductDiagnostics.shared.recordStartup(.root, phone ? .helper : .began) }
        if startsBackgroundWork && !phone {
            ProductDiagnostics.shared.startRing(StartupController.shared.backgroundLaunch ? .system : .user)
        }
        if startsBackgroundWork { AppLocalization.shared.start() }
        if startsBackgroundWork {
            Task.detached(priority: .utility) {
                do { try AppTemporaryFiles.clean() } catch {
                    await ProductDiagnostics.shared.record("temporary.cleanupFailed")
                }
            }
        }
        isPhone = phone
        let prefs = construction?.preferences ?? ProductPreferences(authority: !phone)
        preferences = prefs
        let keychain = RelayConfigurationKeychain()
        let applicationConsent =
            construction?.applicationConsent
            ?? MacApplicationConsentStore(
                persistence: KeychainMacApplicationConsentPersistence(keychain: keychain))
        self.applicationConsent = applicationConsent
        let macControlServices = MacControlServices(
            inputArbiter: inputArbiter,
            notifications: MacNotificationServices(
                consentStore: applicationConsent,
                currentConnection: { pairingID in
                    guard let device = RelaySessionRegistry.shared.deviceID(pairingID: pairingID),
                        let context = RelaySessionRegistry.shared.currentSession(deviceID: device), context.ready
                    else { return nil }
                    return context.owner.uuidString
                }))
        self.macControlServices = macControlServices
        localStatusNotifications = construction?.notifications ?? RelayUserNotifications.shared
        operationalStatusProducer = MacOperationalStatusProducer(
            producer: localStatusNotifications, defaults: construction?.defaults ?? .standard)
        let macPermissionRequests = MacPermissionRequestOSAdapter.makeInbox()
        self.macPermissionRequests = macPermissionRequests
        if !phone && startsBackgroundWork { macPermissionRequests.observeLifetime() }
        let macControlHandler: (any MacControlRequestHandling)? =
            phone || !startsBackgroundWork
            ? nil
            : MacControlRequestHandler(
                hardware: SystemMacControlHardware(services: macControlServices),
                permissionRequests: { input, owner, deadline, sessionLive, live in
                    try await macPermissionRequests.receive(
                        input, owner: owner, admitBefore: deadline, sessionLive: sessionLive, authorized: live)
                })
        clipboardHistory = ClipboardHistoryStore(
            limit: prefs.policy.clipboardHistoryLimit,
            payloadLimitBytes: Int64(prefs.clipboardHistoryLimitMiB) * ClipboardHistoryStore.bytesPerMiB)
        let pairings =
            construction?.pairings
            ?? PairedDeviceStore(
                persistence: keychain,
                revokeApplicationConsent: {
                    try applicationConsent.revoke(pairingID: $0)
                })
        self.pairings = pairings
        localStatusNotifications.setPresentationModeProvider { [weak prefs] packageName in
            return prefs?.policy.notificationMode(for: packageName) ?? .sound
        }
        let activity = construction?.activity ?? ActivityCenter()
        self.activity = activity
        let connection =
            construction?.connection
            ?? ConnectionController(activity: activity, restrictToMain: true, startImmediately: !phone)
        self.connection = connection
        let service =
            construction?.service
            ?? ProductService(
                connection: connection, preferences: prefs,
                startMonitoring: !phone, sessionRole: phone ? .forwardingHelper : .owner,
                probeRunner: LiveCommandRunner(timeout: 5),
                macControlHandler: macControlHandler)
        self.service = service
        macPermissionRequests.selectionLease = { [weak service, weak pairings] owner in
            guard let service, let pairings, let device = pairings.main, device.cleanupPending != true,
                let credentials = try? RelayPairingCredentials(device: device, commitFloor: { _ in }),
                credentials.pairingID == owner.pairingID,
                let selection = service.permissionRequestSelectionLease(owner)
            else { return nil }
            let key = credentials.psk
            return { [weak pairings] in
                guard selection(), let device = pairings?.main, device.cleanupPending != true,
                    let current = try? RelayPairingCredentials(device: device, commitFloor: { _ in })
                else { return false }
                return current.pairingID == owner.pairingID && current.psk == key
            }
        }
        savedPhotos = construction?.library ?? SavedMediaLibrary.shared
        let mirror = construction?.mirror ?? MirroringController(connection: connection, activity: activity)
        self.mirror = mirror
        appWindows =
            construction?.appWindows
            ?? AndroidAppWindowLauncher(connection: connection, mirroring: mirror, activity: activity)
        let collections = construction?.makeCollections() ?? ProductCollections(service: service)
        self.collections = collections
        if let construction {
            recentContent = RecentContentController(
                service: service, cache: construction.cache, library: construction.library,
                defaults: construction.defaults, queue: FileReceiveQueue(work: transferQueue),
                receiptStore: receivedFileReceipts)
        } else {
            recentContent = RecentContentController(
                service: service, queue: FileReceiveQueue(work: transferQueue), receiptStore: receivedFileReceipts)
        }
        let phoneModel = construction?.makePhone() ?? ProductPhoneModel(service: service)
        self.phone = phoneModel
        sharing =
            phone || !startsBackgroundWork ? nil : DirectSharingController(connection: connection, preferences: prefs)
        let mobileData =
            construction?.mobileData
            ?? MobileDataController(
                preferences: prefs,
                connection: connection,
                mirror: mirror,
                activity: activity,
                pairings: pairings,
                sessionRole: phone ? .forwardingHelper : .owner,
                macControlHandler: macControlHandler
            )
        self.mobileData = mobileData
        deviceSetup = DeviceSetupController(
            connection: connection, mobile: mobileData, pairings: pairings, service: service)
        companionUpdate = CompanionUpdateController(
            environment: ProductCompanionUpdateEnvironment(
                service: service, mobileData: mobileData, connection: connection))
        if let handler = macControlHandler as? MacControlRequestHandler {
            let updates = companionUpdate
            let notifications = localStatusNotifications
            Task {
                await handler.setFeatureEnable { [weak pairings, weak prefs, weak service] owner, authorized in
                    guard let pairings, let prefs, let service else { throw MacControlErrorCode.stale }
                    return try await ProductPhoneFeatureEnable.enable(
                        owner: owner, pairings: pairings, preferences: prefs, service: service,
                        authorized: authorized, macNotificationsReady: { notifications.authorization == .enabled })
                }
            }
            Task {
                await handler.setCompanionUpdates { [weak updates] install, deviceID in
                    guard let updates else { throw MacControlErrorCode.unsupported }
                    return try updates.requestedFromPhone(install: install, deviceID: deviceID)
                }
            }
        }
        audio = AudioSharingController(
            engineURL: { [weak connection] in connection?.tool(.scrcpy).executableURL },
            resolve: { [weak service, weak pairings, weak connection] identity, _ in
                guard let service, pairings?.main?.deviceID == identity, service.allows(.screen) else {
                    throw ProductError.notConnected
                }
                if let snapshot = connection?.localRecoverySnapshot {
                    let sdk = try await ADBClient(executableURL: snapshot.executableURL, runner: LiveCommandRunner())
                        .androidSDKVersion(serial: snapshot.device.serial)
                    guard pairings?.main?.deviceID == identity, service.allows(.screen) else {
                        throw ProductError.notConnected
                    }
                    return AudioShareLease(deviceID: identity, serial: snapshot.device.serial, androidSDK: sdk)
                }
                guard let context = service.session else { throw ProductError.notConnected }
                return AudioShareLease(
                    deviceID: identity, serial: "", androidSDK: nil,
                    gateway: try context.gatewayConnection())
            },
            release: { [weak mobileData] lease in
                if let id = lease.tunnelID { await mobileData?.closeAudioEndpoint(id) }
            })
        transferQueue.restoreOperation = { [weak self] row, cancel in
            guard let self else { throw FileTransferRecoveryFailure.unavailable }
            return try await restoreFileTransfer(row, cancel: cancel)
        }
        service.onPhoneHoldChanged = { [weak self] held in self?.mirror.protection.phoneSharingChanged(held: held) }
        mirror.protection.restoreHelper = { [weak mobileData] deviceID in
            try await mobileData?.restoreScreenHelper(deviceID: deviceID) ?? false
        }
        mirror.protection.requestUserADBEnable = { [weak service] deviceID in
            guard let service else { throw ProductError.notConnected }
            try await service.requestADBForScreenCover(deviceID: deviceID)
        }
        companionUpdate.onInstalled = { [weak mobileData] deviceID in
            Task { _ = try? await mobileData?.restoreScreenHelper(deviceID: deviceID) }
        }
        service.onCarrierChange = { [weak self] in self?.mirror.carrierChanged() }
        service.sessionReady = { [weak self] in
            guard let self else { return }
            nextScreenAttempt = .distantPast
            Task {
                await self.helper?.reconnected()
                await self.recoverScreens(retainingDemand: true)
            }
        }
        mobileData.onScreenRecoveryRequested = { [weak self] in
            guard let self else { return }
            nextScreenAttempt = .distantPast
            Task { await self.recoverScreens() }
        }
        mobileData.onScreenRestartRequested = { [weak self] in
            guard let self else { return }
            mirror.resetPreparationAttempts()
            screenGeneration = UUID()
            cancelScreenAttempt()
            nextScreenAttempt = .distantPast
            Task { await self.recoverScreens() }
        }
        mirror.onRecoveryRequested = { [weak self] in
            guard let self else { return }
            self.nextScreenAttempt = .distantPast
            Task { await self.recoverScreens() }
        }
        mirror.onExplicitPreparationRetry = { [weak mobileData] in
            mobileData?.resetScreenTransportAttempts()
        }
        mirror.onScreenClosed = { [weak self] in
            guard let self else { return }
            screenGeneration = UUID()
            cancelScreenAttempt()
            transportHandoffPending = false
            if let request = pendingScreenApplication { appWindows.showPresentationState(nil, for: request.package) }
            pendingScreenApplication = nil
            applicationLaunchAttempts.cancelPending()
            if mirror.closeReason != .user { appWindows.stopAll(reason: mirror.closeReason) }
            mobileData.resetScreenTransportAttempts()
            let closedRequest = mirror.requestID
            Task {
                guard self.mirror.requestID == closedRequest, !self.mirror.wantsScreen, !self.appWindows.hasRequests
                else { return }
                await self.mobileData.closeScreen()
            }
        }
        mirror.onKeyboardLanguageSyncChanged = { [weak self] enabled in
            self?.keyboardLanguageSync.cancel()
            self?.appWindows.updateKeyboardLanguageSync(enabled)
        }
        mirror.onRestorationIntentChanged = { [weak self] in self?.saveScreenRestorationIntent() }
        appWindows.onRestorationIntentChanged = { [weak self] in self?.saveScreenRestorationIntent() }
        sharing?.nativeAdapter = NativeLANSharingAdapter(service: service)
        sharing?.onClipboardApplied = { [weak self] in self?.didApplyClipboardFromPhone() }
        mobileData.onClipboardApplied = { [weak self] in self?.didApplyClipboardFromPhone() }
        service.mobileData = mobileData
        uiControls.attach(to: mirror)
        ConnectionControlsRunner.liftPhoneHold = { [weak self] in await self?.phoneHoldLift.lift() }
        phoneHoldLift.refresh()
        if let handler = macControlHandler as? MacControlRequestHandler {
            Task {
                await handler.setDopp { [weak self] query, device, live in
                    guard let self, !isPhone, preferences.isAuthority, service.mainDeviceID == device, live() else {
                        throw MacControlErrorCode.permissionDenied
                    }
                    guard localStatusNotifications.phoneActionsUnlocked else { throw MacControlErrorCode.locked }
                    return try doppConversation.answer(query, device: device)
                }
            }
            Task {
                await handler.setPhoneQuickControls(
                    sendClipboard: { [weak self] pairingID in
                        guard let self else { return .stale }
                        guard let device = RelaySessionRegistry.shared.deviceID(pairingID: pairingID),
                            device == service.status?.deviceID
                        else {
                            return .unsupported
                        }
                        return await sendCurrentClipboard().quickControlError
                    },
                    phoneOff: { pairingID, seconds in
                        RelaySessionRegistry.shared.phoneTurnedOff(
                            pairingID: pairingID, until: seconds > 0 ? Date().addingTimeInterval(seconds) : nil)
                    })
            }
            Task {
                await handler.setDoppReminders { [weak self] device in
                    guard let self, !isPhone, service.mainDeviceID == device || mobileData.deviceID == device else {
                        return
                    }
                    doppPhone.nudge()
                }
            }
        }
        preferences.$policy.map(\.appearance).removeDuplicates()
            .sink { [weak self] name in
                guard let self, self.mirrorChromeStore.setAppAppearance(name), self.startsBackgroundWork else { return }
                DistributedNotificationCenter.default().postNotificationName(
                    MirrorChromeStore.changedNotification, object: nil, userInfo: nil, deliverImmediately: true)
            }
            .store(in: &subscriptions)
        mirror.linkProvider = { [weak self] in self?.mirrorLink }
        mirror.onLinkAction = { [weak self] action in self?.performMirrorLink(action) }
        service.objectWillChange.merge(with: preferences.objectWillChange).merge(with: pairings.objectWillChange)
            .merge(with: phoneHoldLift.objectWillChange)
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .map { [weak self] _ in self?.mirrorLink }.removeDuplicates()
            .sink { [weak self] link in self?.mirrorLinkChanged(link) }
            .store(in: &subscriptions)
        if startsBackgroundWork && !phone {
            doppAgent.phone = doppPhone
            doppPhone.watch(
                service.objectWillChange.merge(with: mobileData.objectWillChange).map { _ in () }
                    .debounce(for: .milliseconds(300), scheduler: RunLoop.main).eraseToAnyPublisher())
            service.objectWillChange.merge(with: preferences.objectWillChange)
                .debounce(for: .seconds(1), scheduler: RunLoop.main)
                .map { [weak service] _ -> String? in
                    guard let service, service.isConnected, service.allows(.files), let status = service.status else {
                        return nil
                    }
                    return "\(status.deviceID)/\(status.outgoingRevision ?? 0)"
                }
                .removeDuplicates().compactMap { $0 }
                .sink { [weak self] _ in Task { await self?.receiveSharedFiles() } }
                .store(in: &subscriptions)
        }
        refreshPhoneControlSurface()
        collections.onNotificationPolicyEvidenceChanged = { [weak self] in
            await self?.uiControls.notifications.reconcileSavedPolicies()
        }
        if startsBackgroundWork {
            Task { [weak self] in await self?.uiControls.notifications.reconcileSavedPolicies() }
        }
        mirror.onSensitivityChanged = { [weak prefs] value in
            guard let prefs, prefs.isAuthority else { return }
            prefs.setTrackpadSensitivity(value.trackpad)
            prefs.setScrollSensitivity(value.wheel)
        }
        mirror.onQualityChosen = { [weak prefs] megabits in
            guard let prefs, prefs.isAuthority else { return }
            prefs.setMobileScreenBitRate(megabits)
        }
        let prepareInternet = mirror.prepareRelayStream
        let prepareInternetAdditional = mirror.prepareAdditionalStream
        let internetUtility = mirror.gatewayUtility
        mirror.prepareRelayStream = { [weak service, weak mirror, weak prefs] serial in
            if let service, let mirror, service.activeTransport == .local, serial.hasPrefix("gateway:") {
                let profile = mirror.gatewayOptions(prefs?.policy.mobileScreenOptions ?? mirror.options)
                return try await service.prepareLocalScreen(options: profile) { [weak mirror] in
                    mirror?.suspendForRecovery(preservingProtection: true)
                }
            }
            return try await prepareInternet?(serial)
        }
        mirror.prepareAdditionalStream = { [weak service, weak mirror] options in
            if let service, service.activeTransport == .local {
                return try await service.prepareLocalScreen(options: options) { [weak mirror] in
                    mirror?.suspendForRecovery(preservingProtection: true)
                }
            }
            guard let prepareInternetAdditional else { throw GatewayError.closed }
            return try await prepareInternetAdditional(options)
        }
        let internetGuard = mirror.protection.gatewayConnection
        mirror.protection.gatewayConnection = { [weak service] expected in
            guard let service, service.mainDeviceID == expected, service.allows(.screen) else {
                throw GatewayError.closed
            }
            if service.activeTransport == .local {
                guard let session = service.session else { throw GatewayError.closed }
                return try session.gatewayConnection()
            }
            guard let internetGuard else { throw GatewayError.closed }
            return try await internetGuard(expected)
        }
        mirror.gatewayUtility = { [weak service] operation, serial in
            if let service, service.activeTransport == .local {
                return try await service.request(operation.rawValue, target: service.mainDeviceID)
            }
            guard let internetUtility else { throw GatewayError.closed }
            return try await internetUtility(operation, serial)
        }
        mirror.phoneInteractive = { [weak service] in service?.status?.isInteractive }
        configureScreenRecovery()
        mobileData.fileTransferAuthority = { [weak service] feature in service?.allows(feature) == true }
        mobileData.onStatus = { [weak service] in service?.applyMobileStatus($0) }
        mobileData.onNotifications = { [weak self, weak collections] response, freshness in
            guard self != nil else { return false }
            return await collections?.applyRemoteNotifications(response, freshness: freshness) ?? false
        }
        mobileData.onMessageThreads = { [weak self, weak phoneModel] response, freshness, revision in
            guard let self else { return }
            let epoch = mainEpoch
            Task {
                guard self.mainEpoch == epoch else { return }
                await phoneModel?.applyRemoteThreads(response, freshness: freshness, contentRevision: revision)
            }
        }
        mobileData.onCallHistory = { [weak phoneModel] response, freshness, revision in
            phoneModel?.applyRemoteCalls(response, freshness: freshness, contentRevision: revision)
        }
        mobileData.onCallObservation = { [weak phoneModel] in phoneModel?.applyRemoteCallObservation($0, observedAt: $1)
        }
        service.onCallObservation = mobileData.onCallObservation
        mobileData.onCallState = { [weak phoneModel] in phoneModel?.applyRemoteCallState($0) }
        mobileData.onIdleRetirementReady = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                await self.mobileData.reconcileIdleResources(
                    otherWorkActive: self.audio.isRequested
                        || self.companionUpdate.isRunning || self.phone.callState.state != .idle)
            }
        }
        if startsBackgroundWork && !phone
            && (prefs.policy.automaticTransport || prefs.policy.connectionMode == .mobileData)
            && prefs.policy.connectionPermitted
        {
            mobileData.start()
        }

        mirror.options.clipboardAutoSync = false
        if startsBackgroundWork && !phone {
            operationalStatusProducer.attach(
                connection: service.$phase.eraseToAnyPublisher(),
                errors: activity.$errorMessage.map { $0 != nil }.eraseToAnyPublisher(),
                transfers: transferQueue.$rows.eraseToAnyPublisher())
        }
        previewCacheMaintenance.$failure.sink { [weak self] failure in
            self?.previewCacheMaintenanceFailed = failure != nil
        }.store(in: &subscriptions)
        clipboardHistory.observeLimitChanges(from: prefs.$policy).store(in: &subscriptions)
        clipboardHistory.observePayloadLimitChanges(from: prefs.$clipboardHistoryLimitMiB).store(in: &subscriptions)
        prefs.$policy.sink { [weak mirror, weak self] policy in
            guard let self else { return }
            if startsBackgroundWork { self.reconcileClipboardPolicy(policy) }
            mirror?.options.scrollSensitivity = policy.scrollSensitivity
            mirror?.options.trackpadSensitivity = policy.trackpadSensitivity
            self.connection.applyTransportPolicy(policy)
            self.phone.reconcileVisibility(self.service.status, policy: policy)
            self.collections.reconcileVisibility(self.service.status, policy: policy)
            if !policy.connectionPermitted || !policy.permits(.calls) {
                self.bluetooth?.routeAudioToPhone()
            }
            if !policy.connectionPermitted || !policy.permits(.screen) {
                self.screenRestoration.clear()
                self.audio.stop()
                mirror?.stop()
                self.appWindows.stopAll()
                let closedRequest = self.mirror.requestID
                Task {
                    guard self.preferences.policy == policy else { return }
                    guard self.preferences.policy == policy, self.mirror.requestID == closedRequest else { return }
                    await self.mobileData.closeScreen()
                }
            }
        }.store(in: &subscriptions)
        Self.observeAssignedPolicy(prefs) { [weak self] policy in
            guard let self else { return }
            if startsBackgroundWork {
                self.startClipboardAutomation()
                self.updateBluetoothLifecycle()
                if !self.isPhone && (policy.automaticTransport || policy.connectionMode == .mobileData)
                    && policy.connectionPermitted
                {
                    self.mobileData.start()
                } else {
                    self.mobileData.stop()
                }
                self.reconcileShellWork()
            }
            self.reconcileCompanionUpdate()
            await self.recoverScreens()
        }.store(in: &subscriptions)
        configureDeveloperScreenMode()
        service.$screenRoute.removeDuplicates().dropFirst().sink { [weak self] route in
            guard let self else { return }
            Task { self.reconcileCompanionUpdate() }
            self.refreshPhoneControlSurface()
            self.mirror.refreshTransientPreparationAttempts()
            if self.preferences.effectiveDeveloperScreenMode == .wirelessADB {
                Task {
                    self.reconcileAudio()
                    await self.recoverScreens()
                }
                return
            }
            guard self.mirror.wantsScreen || self.appWindows.hasRequests else {
                Task { self.reconcileAudio() }
                return
            }
            if NativeLANStatusContinuity.retainScreen(
                permitted: self.preferences.policy.connectionPermitted && self.preferences.policy.permits(.screen),
                peerRevoked: self.service.status?.policy["screen"] == false,
                samePairedIntent: self.pairings.main.map {
                    self.mirror.recoveryIntent.canResume(deviceID: $0.deviceID, connected: true, permitted: true)
                } ?? false,
                ownsLiveResource: self.mirror.ownsLiveGatewayResource)
            {
                Task {
                    self.reconcileAudio()
                    await self.recoverScreens()
                }
                return
            }
            if route != nil, let device = self.pairings.main?.deviceID {
                self.appWindows.refreshTransientFailures(deviceID: device)
            }
            self.nextScreenAttempt = .distantPast
            Task {
                self.reconcileAudio()
                await self.recoverScreens()
            }
        }.store(in: &subscriptions)
        service.$connectivity.removeDuplicates().sink { [weak self] connectivity in
            Task { @MainActor [weak self] in await self?.reconcileFileCleanup() }
            Task {
                guard let self else { return }
                self.reconcileCompanionUpdate()
                if connectivity == .connected { self.recentContent.connectivityReturned() }
            }
        }.store(in: &subscriptions)
        service.$isExpensiveNetwork.removeDuplicates().sink { [weak self] _ in
            Task { self?.reconcileCompanionUpdate() }
        }.store(in: &subscriptions)
        connection.$devices.sink { [weak self] _ in
            Task { self?.reconcileCompanionUpdate() }
        }.store(in: &subscriptions)
        if startsBackgroundWork, !isPhone { _ = sensitiveCodes }
        service.$status.removeDuplicates().sink { [weak self] status in
            guard let self else { return }
            self.sharing?.observeClipboardPermission(status)
            self.deviceSetup.observeConnection(status)
            if let status, status.isInteractive == true,
                self.service.status?.deviceID == status.deviceID, self.service.status?.isInteractive == false
            {
                self.recordedUnlock.phoneBecameInteractive(deviceID: status.deviceID)
            }
            let readinessReturned = status?.connected == true && self.service.status?.connected != true
            if status?.deviceID == self.pairings.main?.deviceID, status?.policy["screen"] == false {
                self.screenRestoration.clear()
                self.mirror.stop(reason: .transportFailure)
                self.appWindows.stopAll()
            }
            self.phoneUtilities.reconcile(status)
            if readinessReturned { Task { await self.recoverScreens() } }
        }.store(in: &subscriptions)
        service.$status.removeDuplicates()
            .throttle(for: .milliseconds(100), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] status in
                guard let self else { return }
                self.refreshPhoneControlSurface()
                if startsBackgroundWork {
                    self.bluetooth?.observePhoneIdentity(status?.connected == true ? status?.deviceID : nil)
                    self.updateBluetoothLifecycle()
                }
                self.phone.reconcileVisibility(status)
                self.collections.reconcileVisibility(status)
                let epoch = self.mainEpoch
                Task {
                    guard self.mainEpoch == epoch else { return }
                    self.reconcileCompanionUpdate()
                    if startsBackgroundWork { self.reconcileShellWork() }
                    self.reconcileAudio()
                    if startsBackgroundWork {
                        self.reconcilePreviewCache(self.service.status)
                        await self.collections.refreshNotificationsAfterStatusChange(status)
                    }
                    if startsBackgroundWork && self.service.isConnected {
                        let route = "\(self.mainEpoch)|\(String(describing: self.service.screenRoute))"
                        if self.installerCleanupRouteKey != route {
                            self.installerCleanupRouteKey = route
                            await self.companionUpdate.retryPendingCleanup()
                        }
                    } else {
                        self.installerCleanupRouteKey = nil
                    }
                }
            }.store(in: &subscriptions)
        service.onPlaybackRouteChange = { [weak self] in self?.reconcileAudio() }
        service.onIdentityChange = { [weak self, weak collections, weak phoneModel, weak recentContent] in
            if startsBackgroundWork {
                self?.invalidateOfflineContentContext()
                self?.resetClipboardDeviceContext()
            }
            self?.doppConversation.share(with: nil)
            collections?.reset()
            phoneModel?.reset()
            recentContent?.reset()
            self?.previewConnectionKey = nil
            self?.previewWarmTask?.cancel()
            if startsBackgroundWork { Task { await self?.restoreOfflineContent() } }
        }
        pairings.onMainWillChange = { [weak self] in try await self?.stopPreviousMainDevice() }
        pairings.onMainChanged = { [weak self] in self?.activateMainDevice() }
        connection.onVerifiedWirelessRoute = { [weak pairings] deviceID, serial in
            guard let pairings, pairings.main?.deviceID == deviceID else { throw ProductError.changedDevice }
            guard pairings.main?.adbSerials.first(where: PairedDevice.isPersistentNetworkADBRoute) != serial else {
                return
            }
            try await pairings.update { try $0.rememberWirelessRoute(serial, deviceID: deviceID) }
        }
        connection.onVerifiedUSBRoute = { [weak pairings] deviceID, serial in
            guard let pairings, pairings.main?.deviceID == deviceID else { throw ProductError.changedDevice }
            guard !pairings.main!.adbSerials.contains(serial) else { return }
            try await pairings.update { try $0.rememberUSBRoute(serial, deviceID: deviceID) }
        }
        connection.onWirelessSetupCompleted = { [weak pairings] deviceID in
            guard let pairings, pairings.main?.deviceID == deviceID else { throw ProductError.changedDevice }
            try await pairings.update { try $0.enableWirelessBootstrap(deviceID: deviceID) }
        }
        pairings.$value.sink { [weak service, weak connection, weak self] next in
            if let self {
                if self.pairings.isLoaded {
                    connection?.adbRecovery.retain(deviceIDs: Set(next.devices.compactMap(\.deviceID)))
                }
                self.pathManagers = Dictionary(
                    uniqueKeysWithValues: next.devices.compactMap { device in
                        guard device.cleanupPending != true, let id = device.deviceID else { return nil }
                        return (id, RelaySessionRegistry.shared.pathManager(deviceID: id))
                    })
            }
            self?.enableAll.selectionChanged(EnableAllFlow.selection(next.main))
            self?.reconcileScreenRestorationScope(next.main)
            service?.setMainDevice(next.main?.deviceID)
            self?.macPermissionRequests.refresh()
            connection?.updateMainRoutes(
                serials: next.main?.adbSerials ?? [], deviceID: next.main?.deviceID,
                wirelessBootstrapEnabled: next.main?.wirelessBootstrapEnabled == true)
            Task { self?.reconcileCompanionUpdate() }
        }.store(in: &subscriptions)
        pairings.onPairingCommitted = { [weak self] device in
            if let id = device.deviceID {
                Task { [weak self] in
                    guard let self else { return }
                    do {
                        try companionUpdate.resumeAfterPairing(deviceID: id)
                        try await receiptCleanupParticipant.resumeAfterPairing(deviceID: id)
                        await offlineContentStore.resume(device: id)
                        await recentContent.resume(device: id)
                        transferQueue.resumeAfterPairing(deviceID: id)
                        self.phone.resumeMessageDataAfterNewPairing(device: id)
                        await collections.resumeNotificationRepliesAfterPairing(for: id)
                        try await notificationPolicy.resumeAfterPairing(device: id)
                    } catch { cleanupActionFailure = .storage }
                }
            }
        }
        if startsBackgroundWork, !phone, !ProductDiagnostics.isTestExecutable(CommandLine.arguments.first ?? "") {
            appUpdate.start()
            keyboardSourceObserver = MacKeyboardSourceObserver { [weak self] language in
                self?.keyboardLanguageSync.sourceChanged(language)
            }
            mobileData.refreshRelayEnrollment = { [weak self] in await self?.relayEnrollment.refresh() }
            Task {
                let installation = RelayHostInstallation.current
                if let resources = Bundle.main.resourceURL,
                    FileManager.default.fileExists(atPath: resources.appending(path: "HostServices").path),
                    let previous = installation.installedVersion.flatMap(Int.init),
                    let current = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(
                        Int.init), previous < current
                {
                    _ = await relayEnrollment.installHost(
                        tunnel: FileManager.default.fileExists(atPath: installation.tunnelPlist.path))
                }
                relayEnrollment.start()
                let tunnel = tunnelGuide.source as? TunnelSetupGuide
                let tailscale = tailscaleGuide.source as? TailscaleSetupGuide
                mobileData.refreshInternetRelayAddresses = { [weak tunnel, weak tailscale] in
                    await tunnel?.refresh()
                    await tailscale?.refresh()
                }
                mobileData.internetRelayAddresses = { [weak tunnel, weak tailscale] in
                    var addresses: [URL] = []
                    if tunnel?.status?.tunnelLoaded == true, tunnel?.status?.tunnelTurnedOff == false,
                        let hostname = tunnel?.verification?.hostname ?? tunnel?.publicHostname,
                        let url = URL(string: "wss://" + hostname)
                    {
                        addresses.append(url)
                    }
                    if let address = tailscale?.status?.relayURL, let url = URL(string: address) {
                        addresses.append(url)
                    }
                    return addresses
                }
                tunnelGuide.start()
                tailscaleGuide.start()
            }
        }
        if startsBackgroundWork && !phone {
            configureOfflineContent()
            ProductDiagnostics.shared.recordStartup(.savedDevices, .scheduled)
            Task {
                ProductDiagnostics.shared.recordStartup(.loginItem, .began)
                await loginItem.enableIfNeeded()
                ProductDiagnostics.shared.recordStartup(.loginItem, .ready)
                await pairings.load()
                ProductDiagnostics.shared.recordStartup(.cleanup, .began)
                await configureDeviceCleanup()
                ProductDiagnostics.shared.recordStartup(.cleanup, cleanupConfigured ? .ready : .incomplete)
                restoreScreenIntent()
            }
        }
        localStatusNotifications.setIncomingCallHandlers(
            answer: { [weak phoneModel] session in
                Task {
                    guard let phoneModel, phoneModel.callSessionID == session else { return }
                    await phoneModel.answerIncomingCall()
                }
            },
            reject: { [weak phoneModel] session in
                Task {
                    guard let phoneModel, phoneModel.callSessionID == session else { return }
                    await phoneModel.rejectIncomingCall()
                }
            },
            open: { [weak self] in self?.presentPhoneWindow() }
        )
        collections.onOpenNotification = { [weak self] package, name, target in
            guard let self, service.status?.deviceID == target else { return }
            openNotificationTarget(packageName: package, appName: name, target: target)
        }
        localStatusNotifications.setMissedCallOpenHandler { [weak self] in self?.showMainSection(.calls) }
        localStatusNotifications.setIconProvider { [weak collections] package in
            await collections?.notificationIcon(package)
        }
        phoneModel.answerOnMac = { [weak self] in await self?.answerOnMac() }
        if !phone {
            phoneModel.$callAudioFailure.map { failure in
                failure == .returnUnconfirmed || failure == .noCall ? nil : failure
            }.removeDuplicates { ($0 != nil) == ($1 != nil) }
                .compactMap { $0 }.sink { [weak notifications = localStatusNotifications] failure in
                    Task {
                        await notifications?.postStatus(
                            title: L10n.render("통화"),
                            body: failure.userMessage, audible: false)
                    }
                }.store(in: &subscriptions)
        }
        phoneModel.onCallStateChange = { [weak self] state in
            guard startsBackgroundWork else { return }
            self?.reconcileIncomingCall(state)
            self?.reconcileShellWork()
            if state.state == .idle { self?.bluetooth?.finishCurrentCallAudio() }
        }
        if startsBackgroundWork {
            callMonitor = Task { [weak phoneModel] in await phoneModel?.monitorCallState() }
            if !phone { installShellActivityObservers() }
            if !phone, prefs.isAuthority, let handler = macControlHandler as? MacControlRequestHandler {
                Task { [weak self] in
                    guard let self else { return }
                    do { helper = try await HelperController.make(root: self, handler: handler) } catch {
                        helperFailure = error as? HelperError ?? .storeError
                    }
                }
            }
        }
    }

    func reconcilePreviewCache(_ status: ProductStatus?) {
        guard permitsAutomaticContentDownloads else {
            previewWarmTask?.cancel()
            previewWarmTask = nil
            previewConnectionKey = nil
            return
        }
        guard let status, status.connected else { return }
        guard
            RelayPowerPolicy(
                isInteractive: status.isInteractive,
                isMetered: false, isCharging: status.isCharging
            ).permitsWarmup
        else { return }
        let key: String? = "\(status.deviceID)|\(service.allows(.screen))|\(service.allows(.photos))"
        guard previewConnectionKey != key else { return }
        previewConnectionKey = key
        previewWarmTask?.cancel()
        guard key != nil, !isPhone else {
            previewWarmTask = nil
            return
        }
        previewWarmTask = Task { [weak self] in
            guard let self else { return }
            await AutomaticReadExecution.$prefetch.withValue(true) {
                async let icons: Void = service.allows(.screen) ? collections.apps(force: false) : ()
                if service.allows(.photos) { await recentContent.warmAfterConnection() }
                await icons
            }
        }
    }

    func clearCachedContent(legacyDeletionConfirmed: Bool = false) async throws -> Bool {
        service.disconnect()
        invalidateOfflineContentContext()
        await offlineContentWriteTask?.value
        try await offlineContentStore.clear()
        lastOfflineUpdate = nil
        collections.reset()
        phone.reset()
        recentContent.reset()
        imageClipboard?.reset()
        previewConnectionKey = nil
        previewWarmTask?.cancel()
        previewWarmTask = nil
        try await PreviewDiskCache.shared.clear()
        return try await Task.detached {
            try LocalPrivacyStore.deleteLegacyMessageCache(confirmed: legacyDeletionConfirmed)
        }.value
    }
}

extension ProductRoot {
    func makeEnableAllFlow() -> EnableAllFlow {
        EnableAllFlow(
            hooks: EnableAllFlow.Hooks(
                enableMac: { [weak self] authorized in
                    guard let self else { return }
                    await self.uiControls.bulk.enableAll(authorized: authorized)
                },
                askMacNotifications: { [weak self] in
                    guard let self, !self.isPhone, self.localStatusNotifications.authorization != .enabled else {
                        return
                    }
                    _ = await self.localStatusNotifications.requestAuthorization()
                },
                missingPhone: { [weak self] in
                    guard let self, self.service.isConnected else { return [] }
                    return EnableAllFlow.missingPhone(status: self.service.status)
                },
                askPhone: { [weak self] category in
                    guard let self else { return }
                    guard let snapshot = await self.service.requestPhonePermission(category) else { return }
                    await self.service.phonePermissionRequests.waitForCompletion(of: snapshot.requestID)
                    await self.service.refresh(force: true)
                },
                count: { [weak self] in
                    guard let self else { return (0, 0) }
                    return EnableAllFlow.count(
                        prefs: self.preferences, service: self.service,
                        macNotificationsReady: self.localStatusNotifications.authorization == .enabled)
                }, selectedDevice: { [weak self] in EnableAllFlow.selection(self?.pairings.main) },
                remaining: { [weak self] in
                    guard let self else { return [:] }
                    return EnableAllFlow.readiness(
                        prefs: self.preferences, service: self.service,
                        macNotificationsReady: self.localStatusNotifications.authorization == .enabled
                    ).filter { $0.value != .ready }
                },
                phoneOff: { [weak self] in
                    guard let self, self.service.isConnected else { return [] }
                    return EnableAllFlow.phoneOff(status: self.service.status)
                },
                enablePhone: { [weak self] device, authorized in
                    guard let self, let deviceID = device.deviceID else { return Set(ProductFeature.allCases) }
                    return try await self.service.requestPhoneFeaturesEnable(deviceID: deviceID, authorized: authorized)
                },
                refreshPhone: { [weak self] device in
                    guard let self, let deviceID = device.deviceID else { throw ProductError.changedDevice }
                    try await self.service.refreshPhoneFeaturesForSetup(deviceID: deviceID)
                }))
    }
}
