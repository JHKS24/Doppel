import AndroidRelayCore
import AppKit
import Combine
import Foundation
import SwiftUI

extension ProductRoot {
    public func openPhone() { showMainSection(.calls) }

    func presentPhoneWindow() {
        guard !isPhone else { return }
        showMainSection(.calls)
    }

    public func startDesktopHooks() {
        if isPhone {
            if ProcessInfo.processInfo.arguments.contains("--quick") {
                phone.handOffToParent(URL(string: "\(RelayIdentity.current.phoneURLScheme)://quick")!)
            }
            return
        }
        guard quickAccess == nil else { return }
        if Bundle.main.bundleURL.pathExtension == "app" {
            try? MacFindVolume.system.recover()
            NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
                .sink { _ in try? MacFindVolume.system.restore() }.store(in: &subscriptions)
            MacFindLidMonitor.shared.start()
            phone.$callState.map(\.hasLiveCall).removeDuplicates().sink { live in
                Task { await MacFinderController.shared.callChanged(live) }
            }.store(in: &subscriptions)
        }
        WindowSight.shared.follow()
        if !isPhone {
            NotificationCenter.default.publisher(for: Notification.Name("AndroidRelay.shell.navigate"))
                .receive(on: RunLoop.main)
                .sink { [weak self] note in
                    guard let self, let id = note.userInfo?["section"] as? String,
                        let section = ShellSection(rawValue: id)
                    else { return }
                    if section == .messages {
                        self.openMessages(number: note.userInfo?["number"] as? String)
                    } else {
                        self.showMainSection(section)
                    }
                }.store(in: &subscriptions)
            NotificationCenter.default.publisher(for: Notification.Name("AndroidRelay.shell.openScreen"))
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    guard let self else { return }
                    Task {
                        await self.service.refresh(force: true)
                        self.showPhoneScreen()
                    }
                }.store(in: &subscriptions)
        }
        let access = QuickAccess(root: self)
        quickAccess = access
        quickAction = { [weak access] in access?.showPanel() }
        access.install()
        CloseCoordinator.shared.start()
        HelperEngineAdapter.install(root: self)
        APIManagerWindow.shared.root = self
        AIConnections.shared.$selectedID.dropFirst().sink { selected in
            if selected == nil { APIChatWindow.shared.close() } else { HelperPanelPresenter.shared.close() }
        }.store(in: &subscriptions)
        localStatusNotifications.openPermissionRequests = {
            guard let item = SettingsSearchIndex.item("permission-inbox") else { return }
            SettingsNavigator.open(location: V4SettingsEntry.searchLocation(item))
        }
        macPermissionNotice = IncomingPermissionNotice(
            inbox: macPermissionRequests, notifications: localStatusNotifications,
            phoneName: { [weak self] owner in
                self.flatMap {
                    PermissionRequestPresentation.peerName(
                        owner, among: PermissionRequestPresentation.peers($0.pairings))
                }
            })
        localStatusNotifications.openDoppInbox = { [weak self] rule in
            guard let self else { return }
            DoppActivityWindow.shared.open(
                self, page: .rules, notice: DoppRulesPage.newest(doppAgent.items, rule: rule))
        }
        moveNotificationModesOnce()
        localStatusNotifications.ownNoticeAction = { [weak self] id in
            if id.hasPrefix(SharedFileNotice.prefix) { self?.openSharedFileNotice(id) }
            if id.hasPrefix("update.") { self?.appUpdate.checkFromMenu() }
            if id.hasPrefix(ProductCollections.replyNoticePrefix) {
                self?.showNotification(String(id.dropFirst(ProductCollections.replyNoticePrefix.count)))
            }
        }
        appUpdate.onAvailableByItself = { [weak self] version in
            await self?.localStatusNotifications.postStatus(
                title: "\(ProductName.app) \(version)",
                body: L10n.render("새 버전이 나왔어요. 눌러서 무엇이 바뀌었는지 보고 업데이트할 수 있어요."), statusID: "update." + version) == true
        }
        localStatusNotifications.doppAutoAction = { [weak self] entry, undo in
            guard let self else { return }
            if undo, let entry {
                Task {
                    if !(await self.doppAgent.undoFromBanner(entry)) {
                        DoppActivityWindow.shared.open(self, page: .auto, notice: entry)
                    }
                }
            } else {
                DoppActivityWindow.shared.open(self, page: .auto, notice: entry)
            }
        }
        doppAgent.select(service.mainDeviceID)
        collections.onDoppNotifications = { [weak self] device, rows, missed in
            guard let self else { return }
            doppAgent.select(device)
            doppAgent.resumeIfWaiting()
            let profile = collections.notificationSources.first {
                $0.deviceID == device && $0.sourceIsCurrentProfile == true && $0.sourceProfileID != nil
            }?.sourceProfileID
            let inventory =
                collections.notificationInventoryComplete
                ? collections.notifications.filter {
                    collections.permitsNotificationDetail($0.id)
                } : nil
            if !rows.isEmpty || profile != nil || inventory != nil {
                Task { [weak self] in
                    guard let self, service.mainDeviceID == device else { return }
                    await doppAgent.receive(
                        missed ? [] : rows, device: device, currentProfile: profile, inventory: inventory,
                        missed: missed ? rows : [])
                }
            }
        }
        wireVerificationCodes()
        collections.startMonitoring()
        startClipboardAutomation()
        let images = ImageClipboardController(service: service, preferences: preferences)
        images.onApplied = { [weak self] id in
            self?.didApplyClipboardFromPhone(.image(id))
        }
        imageClipboard = images
        images.start()
        updateBluetoothLifecycle(createIfEnabled: true)
    }

    public func showQuickAccess(query: String = "") { quickAccess?.showPanel(query: query) }

    func routeLaunchMessages() {
        let urls = launchMessageURLs
        launchMessageURLs = nil
        for url in urls ?? [] { route(url) }
    }

    public func route(_ url: URL) {
        if isPhone, PhoneURLRoute.parse(url) != nil {
            phone.handOffToParent(url)
            return
        }
        if SettingsNavigator.handle(url) { return }
        let destination = ShellURLDestination.parse(url)
        if destination?.section == .messages, launchMessageURLs != nil {
            launchMessageURLs?.append(url)
            return
        }
        if destination?.section == .messages, let device = pairings.main?.deviceID,
            phone.journalDevice != device
        {
            Task { [weak self] in
                guard let self, pairings.main?.deviceID == device, await phone.restoreOfflineMessages(device: device),
                    pairings.main?.deviceID == device
                else { return }
                if !externalPhoneLinks.route(url) { showMainSection(.messages) }
            }
            return
        }
        if externalPhoneLinks.route(url) { return }
        guard let destination else { return }
        if !isPhone { showMainSection(destination.section) }
    }
}

extension ProductRoot {
    func wireVerificationCodes() {
        guard !isPhone, preferences.isAuthority else { return }
        let started = V2MonotonicClock.now()
        collections.hiddenCodesPrompt = { [weak self] in self?.sensitiveCodes.promptsForHiddenRows == true }
        localStatusNotifications.hiddenCodesPrompt = { [weak self] in self?.sensitiveCodes.promptsForHiddenRows == true
        }
        localStatusNotifications.openHiddenCodes = { SensitiveCodesAccess.openSettings() }
        collections.onFreshNotifications = { [weak self] rows, freshness in
            guard let self, preferences.isAuthority else { return }
            sensitiveCodes.observe(rows: rows)
            codeCopier.notifications(rows, freshness: freshness) { [weak self] row in
                self?.collections.permitsNotificationDetail(row.id) != true
            }
        }
        collections.onMovedNotifications = { [weak self] rows in
            guard let self, preferences.isAuthority else { return }
            let freshness = collections.notificationFreshness
            codeCopier.notifications(rows, freshness: freshness) { [weak self] row in
                self?.collections.permitsDetail(row) != true
            }
            let now = VerificationCodeCopier.phoneNow(
                freshness: freshness, monotonicNow: V2MonotonicClock.now(), macNow: Date())
            let (recent, missed) = ProductCollections.movedForDopp(
                rows.filter { collections.permitsDetail($0) }, phoneNow: now,
                since: now - Int64((V2MonotonicClock.now() - started) * 1_000))
            let device = service.mainDeviceID
            Task { [weak self] in
                guard let self, service.mainDeviceID == device else { return }
                await doppAgent.receive(recent, device: device, missed: missed)
            }
        }
        phone.onFreshThreads = { [weak self] threads, freshness in
            guard let self, preferences.isAuthority, service.allows(.messages) else { return }
            codeCopier.threads(
                threads, freshness: freshness, hidesContent: collections.defaultPreviewPolicy == .hideContent)
        }
        codeCopier.onHeld = { [weak self] in self?.localStatusNotifications.recheckPhoneActionAuthorization() }
        codeUnlock = localStatusNotifications.$phoneActionLockState.sink { [weak self] state in
            guard state == .unlocked else { return }
            Task { @MainActor [weak self] in self?.codeCopier.macUnlocked() }
        }
        codeCopier.onCopied = { [weak self] copy in
            guard let self, codeCopier.enabled else { return }
            codePopup.show(copy)
        }
    }
}

extension ProductRoot {
    static let notificationModesMovedKey = "notificationModesMoved.v1"

    func moveNotificationModesOnce() {
        let defaults = productDefaultsForMigration
        guard preferences.canEdit, !defaults.bool(forKey: Self.notificationModesMovedKey),
            let moved = try? collections.notificationCustomizations.takeDeliveryModes()
        else { return }
        for row in moved { preferences.setMacNotificationMode(row.mode, for: row.packageName, appName: row.appName) }
        defaults.set(true, forKey: Self.notificationModesMovedKey)
    }
}
