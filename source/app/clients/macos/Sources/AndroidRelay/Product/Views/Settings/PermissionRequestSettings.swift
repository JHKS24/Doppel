import AndroidRelayCore
import SwiftUI

enum PermissionRequestDirection: Equatable, Sendable { case incoming, outgoing }

enum PermissionRequestAction: String, CaseIterable, Identifiable, Sendable {
    case deny, cancel, approve, finished
    var id: String { rawValue }
    var title: String {
        switch self {
        case .approve: L10n.render("허용")
        case .deny: L10n.render("거부")
        case .finished: L10n.render("설정을 마쳤어요")
        case .cancel: L10n.render("요청 취소")
        }
    }
    var isPrimary: Bool { self == .approve || self == .finished }
}

enum PermissionRequestPresentation {
    static let phoneCategories = PermissionRequestCategory.allCases.filter(\.isPhone)
    static let phoneSettingsCategories: Set<PermissionRequestCategory> = [.phoneFiles, .phoneAccessibility]
    static func requestablePhoneCategories(
        nearby: SettingsPhonePermissionState,
        settingsRequests: Bool = true
    ) -> [PermissionRequestCategory] {
        phoneCategories.filter {
            ($0 != .phoneBluetooth || nearby != .allowed) && (settingsRequests || !phoneSettingsCategories.contains($0))
        }
    }
    static let macCategories = PermissionRequestCategory.allCases.filter { !$0.isPhone }
    static let visibleRecords = 5

    static func title(_ category: PermissionRequestCategory) -> String {
        switch category {
        case .phoneCalls: L10n.render("전화")
        case .phoneContacts: L10n.render("연락처")
        case .phoneMessages: L10n.render("문자")
        case .phoneNotifications: L10n.render("알림")
        case .phonePhotos: L10n.render("사진")
        case .phoneBluetooth: L10n.render("블루투스")
        case .phoneDoNotDisturb: L10n.render("방해 금지")
        case .phoneFiles: L10n.render("파일")
        case .phoneAccessibility: L10n.render("접근성(화면 가리기)")
        case .macAccessibility: L10n.render("손쉬운 사용")
        case .macScreenRecording: L10n.render("화면 기록")
        }
    }

    static func status(_ status: PermissionRequestStatus, direction: PermissionRequestDirection) -> String {
        switch (status, direction) {
        case (.pending, .incoming): L10n.render("이 Mac에서 허용 대기 중")
        case (.pending, .outgoing): L10n.render("폰에서 허용 대기 중")
        case (.awaitingOS, .incoming): L10n.render("시스템 설정에서 허용 대기 중")
        case (.awaitingOS, .outgoing): L10n.render("폰 설정에서 허용 대기 중")
        case (.granted, _): L10n.render("요청에서 허용 확인됨")
        case (.denied, _): L10n.render("요청 거부됨")
        case (.cancelled, _): L10n.render("요청 취소됨")
        case (.expired, _): L10n.render("요청 시간 만료")
        case (.unsupported, _): L10n.render("권한 요청 지원 안 됨")
        }
    }

    static func allowOnPhone(_ permission: String, noticed: Bool) -> String {
        noticed
            ? L10n.render("폰에서 \(ProductName.app) 알림을 눌러 \(permission) 권한을 허용해 주세요")
            : L10n.render("폰에서 \(ProductName.app)을 열어 \(permission) 권한을 허용해 주세요")
    }

    static func detail(
        _ status: PermissionRequestStatus, direction: PermissionRequestDirection, permission: String,
        noticed: Bool = false
    ) -> String {
        switch (status, direction) {
        case (.pending, .incoming): L10n.render("허용을 누르면 macOS 확인 창이나 설정이 열려요.")
        case (.pending, .outgoing): allowOnPhone(permission, noticed: noticed)
        case (.awaitingOS, .incoming):
            L10n.render("시스템 설정에서 \(ProductName.app)을 허용해 주세요. 설정을 연 것만으로는 허용되지 않아요. 허용하지 않고 끝냈다면 ‘설정을 마쳤어요’를 눌러 주세요.")
        case (.awaitingOS, .outgoing): L10n.render("폰에서 설정을 마칠 때까지 기다려요. 설정을 연 것만으로는 권한이 켜지지 않아요.")
        case (.granted, _): L10n.render("이 요청을 처리하면서 시스템 권한이 허용된 것을 확인했어요. 현재 권한은 상태 화면에서 확인해 주세요.")
        case (.denied, _): ""
        case (.cancelled, _): L10n.render("연결이나 기기가 바뀌거나 요청을 취소해 이 요청이 끝났어요. 운영체제에서 허용한 권한을 취소했다는 뜻은 아니에요.")
        case (.expired, _): L10n.render("응답 시간이 지나 이 요청이 끝났어요. 운영체제에서 허용한 권한의 유효 기간이 만료됐다는 뜻은 아니에요.")
        case (.unsupported, _): L10n.render("이 연결이나 상대 기기는 이 권한 요청을 지원하지 않아요.")
        }
    }

    static func actions(_ status: PermissionRequestStatus, direction: PermissionRequestDirection)
        -> [PermissionRequestAction]
    {
        switch (status, direction) {
        case (.pending, .incoming): [.deny, .approve]
        case (.awaitingOS, .incoming): [.cancel, .finished]
        case (.pending, .outgoing), (.awaitingOS, .outgoing): [.cancel]
        default: []
        }
    }

    static func symbol(_ status: PermissionRequestStatus) -> String {
        switch status {
        case .pending: "clock"
        case .awaitingOS: "gearshape"
        case .granted: "checkmark.circle.fill"
        case .denied: "xmark.circle"
        case .cancelled: "minus.circle"
        case .expired: "hourglass"
        case .unsupported: "exclamationmark.triangle"
        }
    }

    struct Peer: Equatable, Sendable {
        let pairingID: String
        let name: String
    }

    static func peerName(_ owner: PermissionRequestOwner, among peers: [Peer]) -> String? {
        guard !owner.pairingID.isEmpty else { return nil }
        return peers.first { $0.pairingID == owner.pairingID }?.name
    }

    @MainActor static func peers(_ pairings: PairedDeviceStore) -> [Peer] {
        pairings.value.devices.compactMap { device in
            guard device.cleanupPending != true,
                let credentials = try? RelayPairingCredentials(device: device, commitFloor: { _ in })
            else { return nil }
            return Peer(pairingID: credentials.pairingID, name: device.name)
        }
    }
}

struct PermissionRequestRowModel: Equatable, Identifiable {
    let id: UUID
    let direction: PermissionRequestDirection
    let category: PermissionRequestCategory
    let status: PermissionRequestStatus
    let requester: String
    let target: String
    let noticed: Bool
    init(
        _ record: PermissionRequestRecord, direction: PermissionRequestDirection, peerName: String?,
        noticed: Bool = false
    ) {
        id = record.id
        self.direction = direction
        self.noticed = noticed
        category = record.request.category
        status = record.snapshot.status
        let phone = peerName ?? L10n.render("확인되지 않은 폰")
        let mac = L10n.render("이 Mac")
        requester = direction == .incoming ? phone : mac
        target = direction == .incoming ? mac : phone
    }
    var permission: String { PermissionRequestPresentation.title(category) }
    var statusText: String { PermissionRequestPresentation.status(status, direction: direction) }
    var detail: String {
        PermissionRequestPresentation.detail(status, direction: direction, permission: permission, noticed: noticed)
    }
    var actions: [PermissionRequestAction] { PermissionRequestPresentation.actions(status, direction: direction) }
}

@MainActor enum PermissionRequestDecisions {
    @discardableResult static func perform(
        _ action: PermissionRequestAction, ticket: UUID, inbox: PermissionRequestInbox
    ) -> Bool {
        inbox.refresh()
        guard let record = inbox.records.first(where: { $0.id == ticket }),
            PermissionRequestPresentation.actions(record.snapshot.status, direction: .incoming).contains(action)
        else { return false }
        switch action {
        case .approve: inbox.approve(ticket)
        case .deny: inbox.deny(ticket)
        case .cancel: inbox.cancel(ticket)
        case .finished: inbox.completeLocalAttempt(ticket)
        }
        return true
    }

    @discardableResult static func cancel(ticket: UUID, outgoing: PhonePermissionRequestController) -> Bool {
        guard let record = outgoing.records.first(where: { $0.id == ticket }),
            PermissionRequestPresentation.actions(record.snapshot.status, direction: .outgoing).contains(.cancel)
        else { return false }
        outgoing.cancel(category: record.request.category)
        return true
    }

    static func incoming(_ inbox: PermissionRequestInbox, peers: [PermissionRequestPresentation.Peer])
        -> [PermissionRequestRowModel]
    {
        inbox.records.reversed().map {
            PermissionRequestRowModel(
                $0, direction: .incoming, peerName: PermissionRequestPresentation.peerName($0.owner, among: peers))
        }
    }
}

struct PermissionRequestRow: View {
    let model: PermissionRequestRowModel
    var enabled = true
    let perform: (PermissionRequestAction) -> Void
    var body: some View {
        SettingsAdaptiveRow {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                Text(model.permission).fixedSize(horizontal: false, vertical: true)
                Text(L10n.render("요청한 기기: \(model.requester)")).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L10n.render("대상 기기: \(model.target)")).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Label(model.statusText, systemImage: PermissionRequestPresentation.symbol(model.status))
                    .foregroundStyle(
                        model.status == .granted ? AnyShapeStyle(RelayStatusColor.success) : AnyShapeStyle(.primary)
                    )
                    .fixedSize(horizontal: false, vertical: true)
                if !model.detail.isEmpty {
                    Text(model.detail).font(.caption).foregroundStyle(.secondary).fixedSize(
                        horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } trailing: {
            HStack(spacing: RelayMetrics.Spacing.m) {
                ForEach(model.actions) { action in
                    if action.isPrimary {
                        Button(action.title) { perform(action) }.buttonStyle(RelayActionButtonStyle())
                            .accessibilityLabel(model.requester + ", " + model.permission + ", " + action.title)
                    } else {
                        Button(action.title) { perform(action) }
                            .accessibilityLabel(model.requester + ", " + model.permission + ", " + action.title)
                    }
                }
            }.disabled(!enabled)
        }
    }
}

struct PhonePermissionRequestComposer: View {
    @Binding var category: PermissionRequestCategory
    let canSend: Bool
    var categories = PermissionRequestPresentation.phoneCategories
    let send: () -> Void
    var body: some View {
        let title = L10n.render("요청할 폰 권한")
        SettingsAdaptiveRow(leadingWidth: nil) {
            Text(title)
        } trailing: {
            HStack(spacing: RelayMetrics.Spacing.m) {
                Picker(title, selection: $category) {
                    ForEach(categories, id: \.self) { category in
                        Text(PermissionRequestPresentation.title(category)).tag(category)
                    }
                }.labelsHidden().fixedSize()
                Button(L10n.render("폰에 요청"), action: send).disabled(!canSend)
            }
        }
    }
}

struct PermissionRequestSettingsSection: View {
    @ObservedObject var inbox: PermissionRequestInbox
    @ObservedObject var outgoing: PhonePermissionRequestController
    @ObservedObject var pairings: PairedDeviceStore
    let enabled: Bool
    let connected: Bool
    let noticed: Bool
    let nearby: SettingsPhonePermissionState
    let settingsRequests: Bool
    let send: @MainActor (PermissionRequestCategory) async -> Void
    @State private var category: PermissionRequestCategory = .phoneContacts
    @State private var sending = false
    @StateObject private var currentPermissions = MacScreenCapturePermissionState()

    var body: some View {
        let peers = PermissionRequestPresentation.peers(pairings)
        let incoming = PermissionRequestDecisions.incoming(inbox, peers: peers).prefix(
            PermissionRequestPresentation.visibleRecords)
        Section {
            permissionRow(.macAccessibility, allowed: currentPermissions.accessibilityPermitted)
            if MacScreenViewing.offered || currentPermissions.permitted {
                permissionRow(.macScreenRecording, allowed: currentPermissions.permitted)
            }
        } header: {
            SettingsSectionHeader(title: L10n.render("이 Mac의 현재 권한")) {
                RelaySectionReloadButton {
                    currentPermissions.refresh()
                    inbox.refresh()
                }
                .accessibilityLabel(L10n.render("현재 권한 다시 확인"))
            }
        }.onAppear { currentPermissions.refresh() }
            .onChange(of: inbox.records) { currentPermissions.refresh() }
            .settingsSearchTarget("mac-permissions")
        Section {
            if incoming.isEmpty {
                Text(L10n.render("받은 권한 요청이 없어요.")).foregroundStyle(.secondary)
                    .frame(minHeight: RelayMetrics.Size.compactRow)
            }
            ForEach(incoming) { model in
                PermissionRequestRow(model: model, enabled: enabled) { action in
                    PermissionRequestDecisions.perform(action, ticket: model.id, inbox: inbox)
                }
            }
        } header: {
            SettingsSectionHeader(title: L10n.render("받은 권한 요청")) {
                RelaySectionReloadButton { inbox.refresh() }
            }
        } footer: {
            if !incoming.isEmpty {
                Text(L10n.render("일회성 권한 요청 내역이에요. 요청이 취소되거나 만료되어도 운영체제 권한이 취소되지는 않아요."))
                    .font(.callout).foregroundStyle(RelayStatusColor.supporting)
            }
        }
        .onAppear {
            inbox.refresh()
            outgoing.refresh()
        }
        .settingsSearchTarget("permission-inbox")
        Section {
            if nearby == .allowed {
                LabeledContent(PermissionRequestPresentation.title(.phoneBluetooth)) {
                    RelayStateLabel(state: .allowed)
                }
            }
            let choices = PermissionRequestPresentation.requestablePhoneCategories(
                nearby: nearby, settingsRequests: settingsRequests)
            let chosen = choices.contains(category) ? category : .phoneContacts
            let canSend =
                enabled && connected && !sending && outgoing.current(for: chosen)?.snapshot.status.isPending != true
            PhonePermissionRequestComposer(
                category: Binding(get: { chosen }, set: { category = $0 }),
                canSend: canSend, categories: choices
            ) {
                sending = true
                Task {
                    await send(chosen)
                    sending = false
                }
            }
            ForEach(outgoing.records.reversed()) { record in
                let model = PermissionRequestRowModel(
                    record, direction: .outgoing,
                    peerName: PermissionRequestPresentation.peerName(record.owner, among: peers), noticed: noticed)
                PermissionRequestRow(model: model, enabled: enabled) { _ in
                    _ = PermissionRequestDecisions.cancel(ticket: model.id, outgoing: outgoing)
                }
            }
        } header: {
            Text(L10n.render("폰에 권한 요청"))
        } footer: {
            if !connected {
                Text(L10n.render("폰이 연결되면 요청할 수 있어요.")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .settingsSearchTarget("phone-permission-request")
    }

    private func permissionRow(_ category: PermissionRequestCategory, allowed: Bool) -> some View {
        let title = PermissionRequestPresentation.title(category)
        return LabeledContent(title) {
            if allowed {
                RelayStateLabel(state: .allowed)
            } else {
                Button(L10n.render("허용")) {
                    MacPermissionRequestOSAdapter.request(category)
                    currentPermissions.refresh()
                }.accessibilityLabel(title + ", " + L10n.render("허용"))
            }
        }
    }
}

struct PermissionRequestSettings: View {
    let inbox: PermissionRequestInbox
    let outgoing: PhonePermissionRequestController
    let pairings: PairedDeviceStore
    @ObservedObject var service: ProductService
    let enabled: Bool
    var body: some View {
        PermissionRequestSettingsSection(
            inbox: inbox, outgoing: outgoing, pairings: pairings,
            enabled: enabled, connected: service.isConnected, noticed: service.phoneShowsRequestNotice,
            nearby: .init(connected: service.isConnected, available: service.status?.nearbyAccessGranted),
            settingsRequests: service.status?.phoneSettingsRequestsSupported == true
        ) { category in
            _ = await service.requestPhonePermission(category)
        }
    }
}
