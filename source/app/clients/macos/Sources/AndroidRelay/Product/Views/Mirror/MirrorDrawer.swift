import AndroidRelayCore
import AppKit
import Combine
import SwiftUI

private enum MirrorDrawerTab: Int, CaseIterable {
    case notifications, messages, clipboard
    var title: String {
        switch self {
        case .notifications: L10n.render("알림")
        case .messages: L10n.render("문자")
        case .clipboard: L10n.render("클립보드")
        }
    }
    var section: ShellSection {
        switch self {
        case .notifications: .notifications
        case .messages: .messages
        case .clipboard: .clipboard
        }
    }
}

struct MirrorDrawerHost: View {
    let root: ProductRoot
    @ObservedObject var visibility: MirrorDrawerVisibility
    @State private var selection = MirrorDrawerTab.notifications
    @State private var clipboardPreviews = MirrorClipboardPreviews()
    @StateObject private var clipboardRequests = MirrorClipboardRequests()
    var body: some View {
        Group {
            if visibility.isVisible {
                VStack(spacing: 0) {
                    HStack(spacing: RelayMetrics.Spacing.m) {
                        RelayViewChoice(
                            title: L10n.render("곁 서랍"), choices: MirrorDrawerTab.allCases, selection: $selection
                        ) {
                            $0.title
                        }.controlSize(.small)
                        DoppelConversationButton(root: root, origin: .mirror).buttonStyle(.borderless)
                    }.padding(RelayMetrics.Spacing.l)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            switch selection {
                            case .notifications:
                                MirrorDrawerNotifications(
                                    collections: root.collections, service: root.service,
                                    open: { [weak root] item in root?.openNotificationTarget(item) })
                            case .messages:
                                MirrorDrawerMessages(
                                    phone: root.phone, service: root.service,
                                    open: { [weak root] item in
                                        guard let root else { return }
                                        root.showMainSection(.messages)
                                        Task { await root.phone.select(item.id) }
                                    })
                            case .clipboard:
                                MirrorDrawerClipboard(
                                    root: root, previews: clipboardPreviews, requests: clipboardRequests)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button(L10n.render("모두 보기")) { root.showMainSection(selection.section) }
                        .padding(.bottom, RelayMetrics.Spacing.m)
                    Divider()
                    MirrorDrawerDropZone(root: root, sender: root.recentContent.fileSender)
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
            .onReceive(root.clipboardHistory.$items.combineLatest(root.clipboardHistory.$current)) { items, current in
                clipboardRequests.retain(Set(items.map(\.id) + [current?.item.id].compactMap { $0 }))
            }
    }
}

private struct MirrorDrawerNotifications: View {
    @ObservedObject var collections: ProductCollections
    @ObservedObject var service: ProductService
    let open: (AndroidNotificationSnapshot) -> Void
    var body: some View {
        if !service.allows(.notifications) {
            MirrorDrawerEmpty(
                text: service.featureOffReason(.notifications)?.title(.notifications) ?? service.missingPhoneTitle)
        } else {
            let snapshot = collections.notificationSnapshot()
            let rows = Array(snapshot.chronological.prefix(MirrorDrawerLimits.previewRows))
            if rows.isEmpty {
                if collections.refreshingNotifications {
                    ProgressView(L10n.render("알림 불러오는 중")).padding(RelayMetrics.Spacing.l)
                } else if collections.notificationRefreshFailed {
                    MirrorDrawerEmpty(text: L10n.render("알림을 불러오지 못했어요"))
                    Button(L10n.render("새로고침")) { Task { await collections.refreshNotifications() } }
                        .padding(RelayMetrics.Spacing.l)
                } else if !collections.notificationCapturedComplete {
                    MirrorDrawerEmpty(text: L10n.render("폰의 알림을 아직 다 받지 못했어요"))
                } else {
                    MirrorDrawerEmpty(text: L10n.render("새 알림이 없어요"))
                }
            }
            ForEach(rows) { item in
                MirrorDrawerNotificationItem(
                    item: item, collections: collections, service: service, onOpen: { open(item) })
            }
        }
    }
}

struct MirrorDrawerMessages: View {
    @ObservedObject var phone: ProductPhoneModel
    @ObservedObject var service: ProductService
    var open: (AndroidMessageThread) -> Void = { _ in }
    var body: some View {
        let allowed = service.allows(.messages)
        Group {
            if !allowed {
                MirrorDrawerEmpty(
                    text: service.featureOffReason(.messages)?.title(.messages) ?? service.missingPhoneTitle)
            } else {
                switch phone.threadsLoadState.presentation(hasContent: !phone.threads.isEmpty) {
                case .loading: ProgressView(L10n.render("문자 목록 불러오는 중")).padding(RelayMetrics.Spacing.l)
                case .failed:
                    MirrorDrawerEmpty(text: L10n.render("문자 목록을 불러오지 못했어요"))
                    Button(L10n.render("새로고침")) {
                        Task { await phone.refreshMessages(includeHistory: false, force: true) }
                    }.padding(RelayMetrics.Spacing.l)
                case .empty: MirrorDrawerEmpty(text: L10n.render("표시할 문자가 없어요"))
                case .content:
                    ForEach(phone.threads.prefix(MirrorDrawerLimits.previewRows)) { item in
                        MirrorDrawerMessageItem(item: item, phone: phone, service: service, onOpen: { open(item) })
                    }
                }
            }
        }.task(id: allowed) { if allowed { await phone.refreshMessages(includeHistory: false) } }
    }
}

private struct MirrorDrawerClipboard: View {
    let root: ProductRoot
    let previews: MirrorClipboardPreviews
    let requests: MirrorClipboardRequests
    @State private var sendingImage = false
    @ObservedObject var history: ClipboardHistoryStore
    @ObservedObject var service: ProductService
    @ObservedObject var preferences: ProductPreferences
    init(root: ProductRoot, previews: MirrorClipboardPreviews, requests: MirrorClipboardRequests) {
        self.root = root
        self.previews = previews
        self.requests = requests
        history = root.clipboardHistory
        service = root.service
        preferences = root.preferences
    }
    var body: some View {
        if !preferences.policy.permits(.clipboard) {
            MirrorDrawerEmpty(text: L10n.render("클립보드가 꺼져 있어요"))
        } else {
            MirrorDrawerClipboardState(history: history)
            ForEach(history.itemsIncludingCurrentText.prefix(MirrorDrawerLimits.previewRows)) { item in
                MirrorDrawerClipboardItem(
                    item: item, root: root, previews: previews, requests: requests,
                    canSend: preferences.policy.permitsClipboard(.macToPhone) && service.allows(.clipboard)
                        && (item.kind != .image || (!sendingImage && root.imageClipboard?.sendTarget != nil)))
            }
            .onReceive(
                root.$imageClipboard.map { $0?.$isSending.eraseToAnyPublisher() ?? Just(false).eraseToAnyPublisher() }
                    .switchToLatest()
            ) { sendingImage = $0 }
        }
    }
}

private struct MirrorDrawerDropZone: View {
    let root: ProductRoot
    @ObservedObject var sender: PhoneFileSender
    var body: some View {
        VStack(spacing: RelayMetrics.Spacing.m) {
            PhoneFileDropZone(root: root)
            if sender.isBusy { ProgressView().controlSize(.small).accessibilityLabel(L10n.render("파일 보내는 중")) }
            if !sender.message.isEmpty { Text(sender.message).font(.caption).foregroundStyle(.secondary) }
        }.multilineTextAlignment(.center).padding(RelayMetrics.Spacing.l)
    }
}

private struct MirrorDrawerEmpty: View {
    let text: String
    var body: some View { Text(text).font(.callout).foregroundStyle(.secondary).padding(RelayMetrics.Spacing.xl) }
}

struct MirrorDrawerRow: View {
    let title: String
    let bodyText: String
    let symbol: String
    let date: Date
    var image: NSImage? = nil
    var pictureExpected = false
    var pictureFailed = false
    var selectableText = true
    @Environment(\.displayScale) private var displayScale
    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            HStack {
                Label(title, systemImage: symbol).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(title)
                Spacer()
                Text(RelayFormat.listDate(date)).font(.caption2).foregroundStyle(.secondary).fixedSize()
                    .help(RelayFormat.dayAndTime(date))
            }
            if let image {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(
                        maxWidth: image.size.width / displayScale,
                        maxHeight: min(RelayMetrics.Size.mirrorPictureHeight, image.size.height / displayScale)
                    )
                    .accessibilityLabel(title + " " + bodyText)
            } else if pictureExpected {
                if pictureFailed {
                    Label(L10n.render("미리보기를 불러오지 못했어요"), systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small).accessibilityLabel(L10n.render("미리보기 불러오는 중"))
                }
            }
            if !bodyText.isEmpty {
                let text = Text(bodyText).font(image == nil ? .body : .caption)
                    .foregroundStyle(image == nil ? .primary : .secondary)
                    .lineLimit(MirrorDrawerLimits.bodyLines).help(bodyText)
                if selectableText { text.textSelection(.enabled) } else { text }
            }
        }.padding(RelayMetrics.Spacing.l).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) { Divider().padding(.horizontal, RelayMetrics.Spacing.l) }
            .accessibilityElement(children: .combine)
    }
}
