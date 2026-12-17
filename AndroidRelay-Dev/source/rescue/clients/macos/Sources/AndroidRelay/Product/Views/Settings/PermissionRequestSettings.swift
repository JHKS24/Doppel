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

    static func detail(_ status: PermissionRequestStatus, direction: PermissionRequestDirection) -> String {
        switch (status, direction) {
        case (.pending, .incoming): L10n.render("허용을 누르면 이 Mac의 확인 창이나 시스템 설정이 열려요. 권한 허용은 직접 해야 해요.")
        case (.pending, .outgoing): L10n.render("폰에서 직접 허용해야 해요.")
        case (.awaitingOS, .incoming):
            L10n.render("시스템 설정에서 \(ProductName.app)을 허용해 주세요. 설정을 연 것만으로는 허용되지 않아요. 허용하지 않고 끝냈다면 ‘설정을 마쳤어요’를 눌러 주세요.")
        case (.awaitingOS, .outgoing): L10n.render("폰에서 설정을 마칠 때까지 기다려요. 설정을 연 것만으로는 권한이 켜지지 않아요.")
        case (.granted, _): L10n.render("요청을 보낼 당시 운영체제의 허용을 확인했어요. 현재 권한은 상태 화면에서 확인해 주세요.")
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
    init(_ record: PermissionRequestRecord, direction: PermissionRequestDirection, peerName: String?) {
        id = record.id
        self.direction = direction
        category = record.request.category
        status = record.snapshot.status
        let phone = peerName ?? L10n.render("확인되지 않은 폰")
        let mac = L10n.render("이 Mac")
        requester = direction == .incoming ? phone : mac
        target = direction == .incoming ? mac : phone
    }
    var permission: String { PermissionRequestPresentation.title(category) }
    var statusText: String { PermissionRequestPresentation.status(status, direction: direction) }
    var detail: String { PermissionRequestPresentation.detail(status, direction: direction) }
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
        guard let record = outgoing.current, record.id == ticket,
            PermissionRequestPresentation.actions(record.snapshot.status, direction: .outgoing).contains(.cancel)
        else { return false }
        outgoing.cancel()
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

@MainActor final class PermissionRequestApprovalPrompt: ObservableObject {
    @Published private(set) var shown: PermissionRequestRowModel?

    func present(_ model: PermissionRequestRowModel) {
        shown = model.direction == .incoming && model.status == .pending ? model : nil
    }

    func dismiss() { shown = nil }

    func reconcile(_ current: [PermissionRequestRowModel]) {
        guard let shown, current.first(where: { $0.id == shown.id }) != shown else { return }
        self.shown = nil
    }

    @discardableResult func confirm(
        _ model: PermissionRequestRowModel, inbox: PermissionRequestInbox,
        peers: [PermissionRequestPresentation.Peer]
    ) -> Bool {
        shown = nil
        inbox.refresh()
        guard PermissionRequestDecisions.incoming(inbox, peers: peers).first(where: { $0.id == model.id }) == model
        else { return false }
        return PermissionRequestDecisions.perform(.approve, ticket: model.id, inbox: inbox)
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
                    .foregroundStyle(model.status == .granted ? AnyShapeStyle(.green) : AnyShapeStyle(.primary))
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
                        Button(action.title) { perform(action) }.buttonStyle(.borderedProminent)
                            .accessibilityLabel(model.permission + ", " + action.title)
                    } else {
                        Button(action.title) { perform(action) }
                            .accessibilityLabel(model.permission + ", " + action.title)
                    }
                }
            }.disabled(!enabled)
        }
    }
}

struct PhonePermissionRequestComposer: View {
    @Binding var category: PermissionRequestCategory
    let canSend: Bool
    let send: () -> Void
    var body: some View {
        SettingsAdaptiveRow {
            Picker(L10n.render("요청할 폰 권한"), selection: $category) {
                ForEach(PermissionRequestPresentation.phoneCategories, id: \.self) { category in
                    Text(PermissionRequestPresentation.title(category)).tag(category)
                }
            }
        } trailing: {
            Button(L10n.render("폰에 요청"), action: send).disabled(!canSend)
        }
    }
}

struct PermissionRequestSettingsSection: View {
    @ObservedObject var inbox: PermissionRequestInbox
    @ObservedObject var outgoing: PhonePermissionRequestController
    @ObservedObject var pairings: PairedDeviceStore
    @ObservedObject var prompt: PermissionRequestApprovalPrompt
    let enabled: Bool
    let connected: Bool
    let send: @MainActor (PermissionRequestCategory) async -> Void
    @State private var category: PermissionRequestCategory = .phoneContacts
    @State private var sending = false
    @StateObject private var currentPermissions = MacScreenCapturePermissionState()

    var body: some View {
        let peers = PermissionRequestPresentation.peers(pairings)
        let all = PermissionRequestDecisions.incoming(inbox, peers: peers)
        let incoming = Array(all.prefix(PermissionRequestPresentation.visibleRecords))
        Section {
            LabeledContent(
                L10n.render("손쉬운 사용"),
                value: currentPermissions.accessibilityPermitted
                    ? L10n.render("허용됨") : L10n.render("확인 필요"))
            LabeledContent(
                L10n.render("화면 기록"),
                value: currentPermissions.permitted
                    ? L10n.render("허용됨") : L10n.render("확인 필요"))
        } header: {
            HStack {
                Text(L10n.render("이 Mac의 현재 권한"))
                Spacer()
                Button(L10n.render("다시 확인")) {
                    currentPermissions.refresh()
                    inbox.refresh()
                }
                .buttonStyle(.bordered).accessibilityLabel(L10n.render("현재 권한 다시 확인"))
            }
        }.onAppear { currentPermissions.refresh() }
            .settingsSearchTarget("mac-permissions")
        Section {
            if incoming.isEmpty {
                Text(L10n.render("받은 권한 요청이 없어요.")).foregroundStyle(.secondary)
            }
            ForEach(incoming) { model in
                PermissionRequestRow(model: model, enabled: enabled) { action in
                    guard action != .approve else {
                        prompt.present(model)
                        return
                    }
                    PermissionRequestDecisions.perform(action, ticket: model.id, inbox: inbox)
                }
            }
        } header: {
            HStack {
                Text(L10n.render("받은 권한 요청"))
                Spacer()
                Button {
                    inbox.refresh()
                } label: {
                    Label(L10n.render("다시 확인"), systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }
                .buttonStyle(.bordered)
            }
        } footer: {
            if !incoming.isEmpty {
                Text(L10n.render("일회성 권한 요청 내역이에요. 요청이 취소되거나 만료되어도 운영체제 권한이 취소되지는 않아요."))
                    .font(.callout).foregroundStyle(RelayStatusColor.supporting)
            }
        }
        .onAppear {
            inbox.refresh()
            prompt.reconcile(all)
        }
        .settingsSearchTarget("permission-inbox")
        .onChange(of: all) { _, current in prompt.reconcile(current) }
        .confirmationDialog(
            L10n.render("이 권한 요청을 허용할까요?"),
            isPresented: Binding(
                get: { prompt.shown != nil }, set: { if !$0 { prompt.dismiss() } }), titleVisibility: .visible,
            presenting: prompt.shown
        ) { model in
            Button(PermissionRequestAction.approve.title) {
                prompt.confirm(model, inbox: inbox, peers: PermissionRequestPresentation.peers(pairings))
            }
            Button(L10n.render("취소"), role: .cancel) { prompt.dismiss() }
        } message: { model in
            let lines: [String] = [
                L10n.render("요청한 기기: \(model.requester)"), L10n.render("대상 기기: \(model.target)"),
                L10n.render("권한: \(model.permission)"), "", model.detail,
            ]
            Text(lines.joined(separator: "\n"))
        }
        Section(L10n.render("폰에 권한 요청")) {
            PhonePermissionRequestComposer(category: $category, canSend: canSend) {
                let chosen = category
                sending = true
                Task {
                    await send(chosen)
                    sending = false
                }
            }
            if !connected {
                Text(L10n.render("폰이 연결되면 요청할 수 있어요.")).font(.caption).foregroundStyle(.secondary)
            }
            if let record = outgoing.current {
                let model = PermissionRequestRowModel(
                    record, direction: .outgoing,
                    peerName: PermissionRequestPresentation.peerName(record.owner, among: peers))
                PermissionRequestRow(model: model, enabled: enabled) { _ in
                    _ = PermissionRequestDecisions.cancel(ticket: model.id, outgoing: outgoing)
                }
            }
        }
        .settingsSearchTarget("phone-permission-request")
    }

    private var canSend: Bool {
        enabled && connected && !sending && outgoing.current?.snapshot.status.isPending != true
    }
}

struct PermissionRequestSettings: View {
    let inbox: PermissionRequestInbox
    let outgoing: PhonePermissionRequestController
    let pairings: PairedDeviceStore
    @ObservedObject var service: ProductService
    let enabled: Bool
    @StateObject private var prompt = PermissionRequestApprovalPrompt()
    var body: some View {
        PermissionRequestSettingsSection(
            inbox: inbox, outgoing: outgoing, pairings: pairings, prompt: prompt,
            enabled: enabled, connected: service.isConnected
        ) { category in
            _ = await service.requestPhonePermission(category)
        }
    }
}
