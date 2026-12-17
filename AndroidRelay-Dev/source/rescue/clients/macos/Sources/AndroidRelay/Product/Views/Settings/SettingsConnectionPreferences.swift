import AndroidRelayCore
import SwiftUI

struct SettingsConnectionPreferences: View {
    let root: ProductRoot
    let isVisible: Bool
    @ObservedObject private var service: ProductService
    @ObservedObject private var connection: ConnectionController
    @ObservedObject private var pairings: PairedDeviceStore
    @ObservedObject private var prefs: ProductPreferences
    @State private var showsDeviceSetup = false
    @State private var showsAdvanced = false
    @State private var advancedRequest: UUID?
    @State private var removing: PairedDevice?
    @State private var renaming: PairedDevice?
    @State private var nameDraft = ""
    @State private var removalRunning: Set<String> = []
    @State private var completedRemoval: DeviceRemovalCoordinator.Record?
    @ObservedObject private var savedPhotos: SavedPhotoLibrary
    @State private var legacyForget: LegacyForget?
    @State private var askedLegacy: Set<String> = []
    @State private var legacyProblem: String?
    @ObservedObject private var selection = SettingsSelectionState.shared
    private let leading: AnyView?
    private let trailing: AnyView?

    private struct LegacyForget: Identifiable {
        let request: V2CleanupRequest
        let device: String
        var id: String { request.deviceNamespace }
    }

    init(root: ProductRoot, isVisible: Bool = true, leading: AnyView? = nil, trailing: AnyView? = nil) {
        self.leading = leading
        self.trailing = trailing
        self.isVisible = isVisible
        self.root = root
        service = root.service
        connection = root.connection
        pairings = root.pairings
        prefs = root.preferences
        savedPhotos = root.savedPhotos
    }
    var body: some View {
        Form {
            SettingsPageTopSection()
            if pairings.main == nil, let leading { leading }
            Section {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
                    if pairings.problem != nil {
                        Text(L10n.render("저장된 기기를 불러오지 못했어요.")).foregroundStyle(.secondary)
                        if RelayIdentity.current.isClone {
                            KeychainRecoveryRow(recovery: root.keychainRecovery, scope: .pairings) {
                                Task { await pairings.load(allowAuthenticationUI: false) }
                            }
                        } else {
                            Button(L10n.render("페어링 목록 불러오기")) {
                                Task { await pairings.load(allowAuthenticationUI: true) }
                            }.settingsTrailing()
                        }
                    }
                    if pairings.isLoading {
                        ProgressView(L10n.render("페어링 불러오는 중"))
                    } else if pairings.isLoaded && pairings.value.devices.isEmpty {
                        Text(L10n.render("등록된 기기 없음")).foregroundStyle(.secondary)
                    }
                    ForEach(pairings.value.devices) { device in deviceRow(device) }
                    SettingsOrphanDeviceCleanups(
                        root: root, savedProfiles: Set(pairings.value.devices.map(\.id)),
                        running: removalRunning, unscopedCount: savedPhotos.unscopedRecordCount,
                        retry: { retryRemoval($0.request, device: $0.profileID) },
                        forgetLegacy: { legacyForget = LegacyForget(request: $0.request, device: $0.profileID) })
                    SettingsDeviceRemovalNotices(
                        root: root, hasDevices: !pairings.value.devices.isEmpty, completed: completedRemoval,
                        legacyProblem: legacyProblem)
                }.settingsSearchTarget("devices")
            } header: {
                HStack {
                    Text(pairings.main == nil ? L10n.render("기기") : L10n.render("연결된 기기"))
                    Spacer()
                    Button {
                        showsDeviceSetup = true
                    } label: {
                        Label(L10n.render("기기 추가"), systemImage: "plus")
                            .frame(minHeight: 26).contentShape(Rectangle())
                    }.buttonStyle(RelayActionButtonStyle())
                        .help(L10n.render("폰을 무선이나 USB로 연결해요."))
                        .settingsSearchTarget("add-device").settingsTrailing()
                }
            }
            if leading == nil {
                Section(L10n.render("연결 상태")) {
                    LabeledContent(L10n.render("현재 기기"), value: pairings.main?.name ?? L10n.render("연결 대상 없음"))
                    if pairings.main?.configuration.localOnly == true {
                        Text(L10n.render("이 페어링은 서버 없이 USB나 같은 Wi-Fi에서 쓸 수 있어요."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    LabeledContent(L10n.render("상태"), value: service.phase.title)
                    if service.isConnected { ConnectionRouteRows(root: root, isVisible: isVisible) }
                    if service.problem != nil {
                        Text(L10n.render("폰에 연결할 수 없어요. 연결 상태를 다시 확인해 주세요."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    SettingsConnectionButton(service: service).settingsSearchTarget("connection-status")
                    ConnectionControlsRow(root: root)
                }
            }
            Section {
                HStack {
                    Text(L10n.render("연결 방식"))
                    Spacer()
                    Text(SettingsConnectionAdvanced.routeTitle(prefs.policy.transportSelection)).foregroundStyle(
                        .secondary)
                    Button(L10n.render("고급")) { showsAdvanced = true }
                        .help(L10n.render("연결 경로와 인터넷 영상 전송 설정을 열어요."))
                }
            }
            SettingsInternetSection(root: root)
            SettingsOfflineContentSection(root: root)
            SettingsPhoneDataSection(service: service)
            if let trailing { trailing }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showsDeviceSetup) {
            DeviceSetupView(
                setup: root.deviceSetup, connection: connection, mobile: root.mobileData, service: root.service,
                keychainRecovery: root.keychainRecovery,
                relayEnrollment: root.isPhone ? nil : root.relayEnrollment)
        }
        .sheet(
            isPresented: $showsAdvanced,
            onDismiss: {
                if let advancedRequest { selection.consumeItem(of: advancedRequest) }
                advancedRequest = nil
            }
        ) { SettingsConnectionAdvanced(root: root) }
        .onChange(of: selection.selectionID, initial: true) { _, request in
            let advanced = SettingsSearchIndex.item(selection.location.itemID)?.isAdvanced == true
            if advanced { advancedRequest = request }
            showsAdvanced = advanced
        }
        .confirmationDialog(
            L10n.render("페어링을 지울까요?"),
            isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing
        ) { device in
            Button(L10n.render("제거"), role: .destructive) {
                remove(device)
                removing = nil
            }
            Button(L10n.render("취소"), role: .cancel) { removing = nil }
        } message: { device in
            Text(DeviceRemovalPresentation.confirmation(name: device.name))
        }
        .confirmationDialog(
            DeviceRemovalPresentation.legacyQuestion,
            isPresented: Binding(get: { legacyForget != nil }, set: { if !$0 { legacyForget = nil } }),
            presenting: legacyForget
        ) { pending in
            Button(DeviceRemovalPresentation.legacyConfirm, role: .destructive) {
                legacyForget = nil
                forgetLegacyAndRetry(pending)
            }
            Button(L10n.render("취소"), role: .cancel) { legacyForget = nil }
        } message: { _ in
            Text(DeviceRemovalPresentation.legacyExplanation)
        }
        .alert(
            L10n.render("기기 이름"),
            isPresented: Binding(
                get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming
        ) { device in
            TextField(L10n.render("이름"), text: $nameDraft)
            Button(L10n.render("저장")) {
                root.renamePairedDevice(device.id, name: nameDraft)
                renaming = nil
            }
            Button(L10n.render("취소"), role: .cancel) { renaming = nil }
        }
    }

    private func canUse(_ device: PairedDevice) -> Bool {
        pairings.isLoaded && !pairings.isLoading && device.id != pairings.main?.id && device.cleanupPending != true
    }
    private func remove(_ device: PairedDevice) {
        guard
            DeviceRemovalPresentation.canBeginRemoval(
                missingOwners: root.missingCleanupOwners,
                cleanupPending: device.cleanupPending == true), removalRunning.insert(device.id).inserted
        else { return }
        completedRemoval = nil
        legacyProblem = nil
        Task {
            let before = root.cleanupRecords
            await root.beginDeviceRemoval(device.id)
            completedRemoval = DeviceRemovalPresentation.completed(before: before, after: root.cleanupRecords)
            removalRunning.remove(device.id)
            offerLegacyForget(device.id)
        }
    }
    private func retryRemoval(_ request: V2CleanupRequest, device: String) {
        guard removalRunning.insert(device).inserted else { return }
        completedRemoval = nil
        Task {
            let before = root.cleanupRecords
            await root.retryDeviceCleanup(request)
            completedRemoval = DeviceRemovalPresentation.completed(before: before, after: root.cleanupRecords)
            removalRunning.remove(device)
            offerLegacyForget(device)
        }
    }
    private func offerLegacyForget(_ device: String) {
        let record = DeviceRemovalPresentation.record(for: device, in: root.cleanupRecords)
        guard let record,
            DeviceRemovalPresentation.needsLegacyForget(record: record, unscopedCount: savedPhotos.unscopedRecordCount),
            askedLegacy.insert(record.request.deviceNamespace).inserted
        else { return }
        legacyForget = LegacyForget(request: record.request, device: device)
    }
    private func forgetLegacyAndRetry(_ pending: LegacyForget) {
        Task {
            do { try await savedPhotos.forgetUnscopedMetadata(confirmed: true) } catch {
                legacyProblem = DeviceRemovalPresentation.legacyFailed
                return
            }
            legacyProblem = nil
            retryRemoval(pending.request, device: pending.device)
        }
    }
    private func deviceRole(_ device: PairedDevice) -> String {
        if pairings.main?.id == device.id { return L10n.render("사용 중") }
        if prefs.policy.developer && device.id == pairings.value.testDeviceID {
            return L10n.render("시험 기기")
        }
        return device.id == pairings.value.mainID ? L10n.render("주 기기") : L10n.render("페어링 저장됨")
    }
    private func deviceRow(_ device: PairedDevice) -> some View {
        let current = leading != nil && device.id == pairings.main?.id
        return SettingsAdaptiveRow {
            HStack(spacing: RelayMetrics.Spacing.l) {
                if !current { Image(systemName: "iphone").foregroundStyle(.secondary).accessibilityHidden(true) }
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    if current, let leading {
                        leading
                    } else {
                        Text(device.name).fixedSize(horizontal: false, vertical: true)
                    }
                    SettingsDeviceRemovalStatus(
                        root: root, device: device, role: current ? "" : deviceRole(device),
                        running: removalRunning.contains(device.id), unscopedCount: savedPhotos.unscopedRecordCount,
                        retry: { retryRemoval($0, device: device.id) },
                        forgetLegacy: { legacyForget = LegacyForget(request: $0, device: device.id) })
                }
            }
        } trailing: {
            HStack(spacing: RelayMetrics.Spacing.m) {
                if canUse(device) {
                    Button(L10n.render("이 기기 사용")) { root.selectShellDevice(device.id) }.settingsTrailing()
                }
                if !current {
                    Button {
                        nameDraft = device.name
                        renaming = device
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .accessibilityLabel(L10n.render("\(device.name) 이름 바꾸기"))
                    .help(L10n.render("기기 이름 바꾸기"))
                    .disabled(device.cleanupPending == true)
                }
                SettingsDeviceRemoveButton(root: root, device: device, running: removalRunning.contains(device.id)) {
                    removing = device
                }
            }
        }
        .contextMenu {
            Button(L10n.render("이 기기 사용")) { root.selectShellDevice(device.id) }.disabled(!canUse(device))
            Button(L10n.render("기기 이름 바꾸기")) {
                nameDraft = device.name
                renaming = device
            }.disabled(device.cleanupPending == true)
            Button(L10n.render("이 Mac에서 기기 지우기"), role: .destructive) { removing = device }
                .disabled(
                    removalRunning.contains(device.id)
                        || !DeviceRemovalPresentation.canBeginRemoval(
                            missingOwners: root.missingCleanupOwners, cleanupPending: device.cleanupPending == true)
                )
        }
    }
}
