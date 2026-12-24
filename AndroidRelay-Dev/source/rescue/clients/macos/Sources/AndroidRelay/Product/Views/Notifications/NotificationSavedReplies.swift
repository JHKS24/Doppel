import AndroidRelayCore
import AppKit
import Combine
import SwiftUI

struct NotificationSavedReplies: View {
    let collection: ProductCollections
    let actionsAllowed: Bool
    var receiptsAvailable = false
    var locked = false
    @StateObject private var observation: NotificationReplyObservation
    @State private var expanded = true
    @State private var checking = Set<String>()
    @State private var restored: [String: Bool] = [:]

    init(collection: ProductCollections, actionsAllowed: Bool, receiptsAvailable: Bool = false, locked: Bool = false) {
        self.collection = collection
        self.actionsAllowed = actionsAllowed
        self.receiptsAvailable = receiptsAvailable
        self.locked = locked
        _observation = StateObject(wrappedValue: NotificationReplyObservation(collection: collection))
    }

    var body: some View {
        let entries = NotificationReplyPresentation.attention(observation.replies)
        if !entries.isEmpty {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                    if NotificationReplyPresentation.journalFull(observation.replies) {
                        Label(L10n.render("미확인 답장을 정리한 뒤 다시 시도해 주세요"), systemImage: "tray.full")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    let list = VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                        ForEach(entries) { entry in
                            Divider()
                            row(entry)
                        }
                    }
                    ViewThatFits(in: .vertical) {
                        list
                        ScrollView { list }.frame(height: 240)
                    }.frame(maxHeight: 240, alignment: .top).fixedSize(horizontal: false, vertical: true)
                    if let note = NotificationReplyPresentation.retentionNote(entries) {
                        Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(
                            horizontal: false, vertical: true)
                    }
                }.padding(.top, RelayMetrics.Spacing.m)
            } label: {
                Label(L10n.render("답장 보관함 \(entries.count)개"), systemImage: "tray")
                    .font(.body.weight(.medium))
            }
            .tint(.secondary)
            .padding(RelayMetrics.Spacing.l)
            .relayCard()
            .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.bottom, RelayMetrics.Spacing.m)
            .onReceive(collection.replyDraftRestore.completed) { restored[$0.id] = $0.inserted }
        }
    }

    private func row(_ entry: NotificationReplyOperation) -> some View {
        let source = collection.replySource(entry)
        let running =
            observation.pending.contains(entry.notificationID) || entry.state == .submitting
            || checking.contains(entry.id)
        return VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.m) {
                Text(source.map { $0.appName + ", " + $0.title } ?? L10n.render("목록에 없는 알림에 쓴 답장"))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: RelayMetrics.Spacing.m)
                if running { ProgressView().controlSize(.mini) }
                Text(NotificationReplyPresentation.status(entry.state)).font(.caption)
                    .foregroundStyle(entry.state == .failed ? RelayStatusColor.danger : .secondary).fixedSize()
            }
            if NotificationReplyPresentation.keepsText(entry.state) {
                Text(entry.text).lineLimit(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let note = NotificationReplyPresentation.savedNote(
                state: entry.state, sentBefore: entry.transportRequestID != nil,
                locked: locked, running: running)
            {
                Label(note, systemImage: locked ? "lock" : "tray").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let inserted = restored[entry.id] {
                Text(
                    inserted
                        ? L10n.render("알림의 답장 칸에 넣었어요. 보내면 새 답장으로 보내요.")
                        : NotificationOperationNotice.failed(.action).message
                )
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if entry.state == .unknown, observation.lookupUnavailable.contains(entry.id) {
                Text(L10n.render("이 폰에서는 결과를 확인할 수 없어요")).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HelperFlowLayout {
                if let recovery = NotificationReplyPresentation.recovery(entry.state),
                    recovery == .send || !observation.lookupUnavailable.contains(entry.id)
                {
                    Button(NotificationReplyPresentation.recoveryTitle(recovery)) { recover(entry, recovery) }
                        .disabled(running || !actionsAllowed)
                }
                if NotificationReplyDraftRestore.canRestore(entry, currentDevice: collection.notificationDeviceID),
                    source?.replyAction != nil
                {
                    Button(L10n.render("답장 칸에 다시 넣기")) {
                        restored[entry.id] = nil
                        collection.replyDraftRestore.restore(entry, currentDevice: collection.notificationDeviceID)
                    }
                    .help(L10n.render("이 답장을 알림의 답장 칸에 넣어요. 보내면 새 답장으로 보내요."))
                }
                if NotificationReplyPresentation.keepsText(entry.state) {
                    Button(L10n.render("복사")) {
                        NSPasteboard.relay.clearContents()
                        NSPasteboard.relay.setString(entry.text, forType: .string)
                    }
                }
                if NotificationReplyPresentation.canDiscard(entry.state) {
                    Button(L10n.render("삭제"), role: .destructive) { Task { await collection.discardReply(entry.id) } }
                        .disabled(running)
                }
            }
            .buttonStyle(RelayActionButtonStyle())
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .accessibilityElement(children: .contain)
    }

    private func recover(_ entry: NotificationReplyOperation, _ recovery: NotificationReplyPresentation.Recovery) {
        guard !checking.contains(entry.id) else { return }
        checking.insert(entry.id)
        Task {
            defer { checking.remove(entry.id) }
            if recovery == .check, receiptsAvailable, entry.transportRequestID != nil {
                let result = await collection.checkNotificationActionReceipt(
                    notificationID: entry.notificationID, requestID: entry.id)
                guard result == .unavailable || result == .unknown else { return }
            }
            await collection.recoverReply(entry.id)
        }
    }
}

struct NotificationListNotices: View {
    @ObservedObject var collection: ProductCollections
    @ObservedObject var notifications: RelayUserNotifications
    let hasRows: Bool

    var body: some View {
        let notices = NotificationListNotice.current(
            complete: collection.notificationInventoryComplete, hasRows: hasRows,
            stale: collection.notificationsAreStale, refreshFailed: collection.notificationRefreshFailed,
            unlockRequired: notifications.actionRequiresUnlock, latestIssue: collection.notificationActionIssue,
            operationIssues: collection.notificationActionOperations.values.map(\.issue))
        if !notices.isEmpty {
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                ForEach(notices, id: \.self) { notice in
                    Label(notice.message, systemImage: notice.symbol)
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.bottom, RelayMetrics.Spacing.m)
        }
    }
}

@MainActor final class NotificationReplyDraftRestore {
    struct Key: Hashable {
        let deviceID: String
        let notificationID: String
    }
    private var pending: [Key: NotificationReplyOperation] = [:]
    let restored = PassthroughSubject<Key, Never>()
    let completed = PassthroughSubject<(id: String, inserted: Bool), Never>()

    static func canRestore(_ entry: NotificationReplyOperation, currentDevice: String?) -> Bool {
        entry.state == .failed && entry.deviceID == currentDevice
    }
    func restore(_ entry: NotificationReplyOperation, currentDevice: String?) {
        guard Self.canRestore(entry, currentDevice: currentDevice) else { return }
        let key = Key(deviceID: entry.deviceID, notificationID: entry.notificationID)
        pending[key] = entry
        restored.send(key)
    }
    func take(deviceID: String?, notificationID: String, insert: (NotificationReplyOperation) -> Bool) {
        guard let deviceID,
            let entry = pending.removeValue(forKey: Key(deviceID: deviceID, notificationID: notificationID))
        else { return }
        completed.send((entry.id, insert(entry)))
    }
    func keepSources(_ rows: [AndroidNotificationSnapshot]) {
        for (key, entry) in pending
        where !rows.contains(where: { $0.id == key.notificationID && $0.replyAction != nil }) {
            pending.removeValue(forKey: key)
            completed.send((entry.id, false))
        }
    }
}

@MainActor final class NotificationReplyDraft: ObservableObject {
    @Published var text = ""
    @Published var open = false { didSet { if open != oldValue { changed(open) } } }
    func add(_ value: String) {
        text = text.isEmpty ? value : text + "\n" + value
        open = true
    }
    fileprivate var action: String?
    fileprivate var changed: (Bool) -> Void = { _ in }
}

@MainActor final class NotificationReplyDrafts: ObservableObject {
    struct Key: Hashable {
        let deviceID: String
        let notificationID: String
        let title: String
    }
    @Published private(set) var answering = Set<Key>()
    private var drafts: [Key: NotificationReplyDraft] = [:]

    nonisolated static func conversation(_ title: String) -> String {
        title.replacingOccurrences(of: #"\s*\([^()]*\d[^()]*\)|(?<=: )[^:]+$"#, with: "", options: .regularExpression)
    }

    func draft(deviceID: String?, notificationID: String, title: String = "", action: String? = nil)
        -> NotificationReplyDraft
    {
        let key = Key(deviceID: deviceID ?? "", notificationID: notificationID, title: Self.conversation(title))
        let titled = drafts[key]
        if let titled, titled.action == action { return titled }
        let same =
            action == nil
            ? nil
            : drafts.first {
                $0.key.deviceID == key.deviceID && $0.key.notificationID == notificationID && $0.value.action == action
            }?.value
        if let draft = same ?? titled {
            draft.action = action
            return draft
        }
        let draft = NotificationReplyDraft()
        draft.action = action
        draft.changed = { [weak self] open in
            if open { self?.answering.insert(key) } else { self?.answering.remove(key) }
        }
        drafts[key] = draft
        return draft
    }

    func answering(on deviceID: String?) -> Set<String> {
        Set(answering.filter { $0.deviceID == deviceID }.map(\.notificationID))
    }

    func keepSources(_ rows: [AndroidNotificationSnapshot], deviceID: String?) {
        let listed = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        drafts = drafts.filter { key, draft in
            guard key.deviceID == deviceID, let row = listed[key.notificationID] else {
                return draft.open || !draft.text.isEmpty
            }
            if Self.conversation(row.title) == key.title || row.replyAction.map({ $0.id == draft.action }) == true {
                return true
            }
            draft.open = false
            return !draft.text.isEmpty
        }
    }

    func forget(deviceID: String) {
        for (key, draft) in drafts where key.deviceID == deviceID {
            draft.text = ""
            draft.open = false
            drafts[key] = nil
        }
    }
}
