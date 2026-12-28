import AndroidRelayCore
import Combine
import SwiftUI

@MainActor final class ClipboardRoute: ObservableObject {
    private let internet: MobileDataController
    private let local: DirectSharingController?
    private let pasteboard: NSPasteboard
    private let receiveImage: @MainActor (PasteboardReplacement.Request) async throws -> Bool
    private var changes = Set<AnyCancellable>()

    init(
        internet: MobileDataController, local: DirectSharingController?, pasteboard: NSPasteboard = .relay,
        receiveImage: @escaping @MainActor (PasteboardReplacement.Request) async throws -> Bool = { _ in false }
    ) {
        self.internet = internet
        self.local = local
        self.pasteboard = pasteboard
        self.receiveImage = receiveImage
        internet.$draft.map { _ in () }.merge(with: internet.$isReceivingClipboard.map { _ in () })
            .dropFirst(2).receive(on: DispatchQueue.main).sink { [weak self] in self?.objectWillChange.send() }.store(
                in: &changes)
        local?.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &changes)
    }

    var isReceiving: Bool { internet.isReceivingClipboard || local?.isReceivingClipboard == true }
    func draft(overInternet: Bool) -> String { overInternet ? internet.draft : local?.draft ?? "" }
    func write(_ text: String) {
        internet.draft = text
        local?.draft = text
    }
    func receive(overInternet: Bool) async -> ClipboardReceiveCompletion {
        let request = PasteboardReplacement.beginRequest(
            for: pasteboard.name, changeCount: pasteboard.changeCount, kind: .manual)
        defer { request.finish() }
        let image: @MainActor () async throws -> Bool = { [receiveImage, pasteboard] in
            guard request.matches(changeCount: pasteboard.changeCount) else { throw SharingError.clipboardChanged }
            return try await receiveImage(request)
        }
        return overInternet
            ? await internet.receiveClipboardCompletion(receiveImage: image)
            : await local?.receiveClipboardCompletion(receiveImage: image) ?? .disconnected
    }
    func cancelReceive() {
        internet.cancelClipboardReceive()
        local?.cancelClipboardReceive()
    }
}

struct ProductNotificationDeliveryMenu: View {
    private struct EditorSnapshot: Identifiable {
        let id = UUID()
        let sources: [NotificationSource]
    }
    @ObservedObject var collection: ProductCollections
    let destinations: NotificationPolicyModel
    @State private var editor: EditorSnapshot?
    var body: some View {
        Button {
            editor = EditorSnapshot(sources: NotificationPackageRows.packageWide(collection.notificationSources))
        } label: {
            Label(L10n.render("알림 설정"), systemImage: "slider.horizontal.3")
        }
        .help(L10n.render("앱별 소리와 읽음 처리, 자동으로 지울 알림을 정해요."))
        .sheet(item: $editor) { snapshot in
            NotificationQuickSettings(collection: collection, destinations: destinations, sources: snapshot.sources) {
                editor = nil
            }
        }
    }
}

struct NotificationQuickSettings: View {
    @ObservedObject var collection: ProductCollections
    let destinations: NotificationPolicyModel
    let sources: [NotificationSource]
    let close: () -> Void
    @EnvironmentObject private var prefs: ProductPreferences

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xl) {
            HStack {
                Text(L10n.render("알림 설정")).font(.headline)
                Spacer()
                Button(L10n.render("모든 알림 설정 열기")) {
                    close()
                    SettingsNavigator.open(.notifications)
                }
                .buttonStyle(RelayActionButtonStyle())
                EscapeCloseButton { close() }
                Button(L10n.render("완료")) { close() }.relayDefaultAction()
            }
            Form {
                NotificationAutoDismissSection(collection: collection).disabled(!prefs.isAuthority)
                Section(L10n.render("앱별 알림")) {
                    if sources.isEmpty {
                        Text(L10n.render("활성 알림 앱이 없어요")).foregroundStyle(.secondary)
                    }
                    ForEach(sources) { source in
                        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                            NotificationDeliveryRow(collection: collection, destinations: destinations, source: source)
                            NotificationAutoReadRow(destinations: destinations, source: source)
                        }
                    }
                }
            }.formStyle(.grouped)
        }
        .padding(RelayMetrics.Spacing.xxl)
        .frame(
            minWidth: RelayMetrics.Size.inspectorMinWidth, idealWidth: RelayMetrics.Size.utilityNotificationSheetWidth,
            idealHeight: min(
                RelayMetrics.Size.utilityNotificationSheetHeight,
                CGFloat(sources.count + collection.autoDismissRules.count + 2)
                    * RelayMetrics.Size.utilityNotificationRowHeight
                    + RelayMetrics.Size.utilityNotificationHeaderHeight)
        )
        .task { for source in sources { await destinations.refreshCapability(for: source.packageName) } }
    }
}

struct NotificationAutoReadRow: View {
    @ObservedObject var destinations: NotificationPolicyModel
    let source: NotificationSource

    var body: some View {
        let package = source.packageName
        let policy = destinations.policy(for: package)
        if !NotificationDestinationSection.removesOriginal(policy.destination), policy.destination != .phoneOnly,
            case .available(let isOn) = AutoReadPresentation(
                capability: destinations.readCapability(for: package), policy: policy)
        {
            Toggle(
                L10n.render("알림을 자동으로 읽음 처리"),
                isOn: Binding(
                    get: { isOn },
                    set: { value in Task { await destinations.setAutoRead(value, for: package) } })
            ).settingsSwitch()
                .accessibilityLabel(source.appName + ", " + L10n.render("알림을 자동으로 읽음 처리"))
        }
    }
}

struct NotificationDeliveryRow: View {
    let collection: ProductCollections
    @ObservedObject var destinations: NotificationPolicyModel
    let source: NotificationSource

    var body: some View {
        let app = HStack(spacing: RelayMetrics.Spacing.m) {
            NotificationAppIcon(source: source, collection: collection, edge: RelayMetrics.Size.iconLarge)
            Text(verbatim: source.appName).lineLimit(1).truncationMode(.tail).help(source.appName)
                .frame(minWidth: 56, idealWidth: 80, maxWidth: .infinity, alignment: .leading)
        }
        let choice = NotificationAppModePicker(
            collection: collection, packageName: source.packageName,
            appName: source.appName, inline: true,
            phoneOnly: destinations.policy(for: source.packageName).destination == .phoneOnly
        ).controlSize(.small)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: RelayMetrics.Spacing.m) {
                app
                choice.fixedSize()
            }
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                app
                choice
            }
        }
    }
}

struct NotificationAppModePicker: View {
    @EnvironmentObject private var prefs: ProductPreferences
    let collection: ProductCollections
    let packageName: String
    let appName: String
    var inline = false
    var phoneOnly: Bool? = nil

    var body: some View {
        let isPhoneOnly = self.phoneOnly ?? collection.isPhoneOnlyDestination(packageName)
        let selection = Binding<MacNotificationMode?>(
            get: {
                if !isPhoneOnly, !collection.isNotificationEnabled(for: packageName) { return .off }
                return prefs.policy.macNotificationOverrides[packageName]
            },
            set: { mode in
                guard prefs.isAuthority else { return }
                collection.setMacNotificationMode(mode, for: packageName, appName: appName)
            }
        )
        let title = L10n.render("\(appName) 알림 방식")
        Group {
            if inline {
                RelayViewChoice(
                    title: title, choices: [nil] + MacNotificationMode.allCases.map(Optional.some),
                    selection: selection
                ) { mode in
                    switch mode {
                    case nil: L10n.render("기본값")
                    case .sound: L10n.render("소리")
                    case .silent: L10n.render("무음")
                    case .off: L10n.render("전송 안 함")
                    }
                }
            } else {
                Picker(appName, selection: selection) {
                    Text(L10n.render("기본값 따르기")).tag(MacNotificationMode?.none)
                    ForEach(MacNotificationMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(Optional(mode))
                    }
                }
            }
        }
        .disabled(!prefs.canEdit)
        .accessibilityLabel(title)
    }
}
extension RelayMetrics.Size {
    fileprivate static let utilityNotificationSheetWidth: CGFloat = 500
    fileprivate static let utilityNotificationSheetHeight: CGFloat = 600
    fileprivate static let utilityNotificationRowHeight: CGFloat = 88
    fileprivate static let utilityNotificationHeaderHeight: CGFloat = 110
}
