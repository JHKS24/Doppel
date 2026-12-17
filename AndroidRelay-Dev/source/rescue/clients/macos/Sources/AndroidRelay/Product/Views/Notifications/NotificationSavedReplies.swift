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
    @State private var restored = Set<String>()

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
                    ForEach(entries) { entry in
                        Divider()
                        row(entry)
                    }
                    if let note = NotificationReplyPresentation.retentionNote(entries) {
                        Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(
                            horizontal: false, vertical: true)
                    }
                }.padding(.top, RelayMetrics.Spacing.s)
            } label: {
                Label(L10n.render("답장 보관함 \(entries.count)개"), systemImage: "tray")
                    .font(.body.weight(.medium))
            }
            .tint(.secondary)
            .padding(RelayMetrics.Spacing.l)
            .background(
                Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.large)
            )
            .overlay {
                RoundedRectangle(cornerRadius: RelayMetrics.Radius.large).strokeBorder(Color(nsColor: .separatorColor))
            }
            .padding(.horizontal, RelayMetrics.Spacing.xxl).padding(.bottom, RelayMetrics.Spacing.m)
        }
    }

    private func row(_ entry: NotificationReplyOperation) -> some View {
        let source = collection.notifications.first { $0.id == entry.notificationID }
        let running =
            observation.pending.contains(entry.notificationID) || entry.state == .submitting
            || checking.contains(entry.id)
        return VStack(alignment: .leading, spacing: RelayMetrics.Spacing.s) {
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
            if restored.contains(entry.id) {
                Text(L10n.render("알림의 답장 칸에 넣었어요. 보내면 새 답장으로 보내요."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if entry.state == .unknown, observation.lookupUnavailable.contains(entry.id) {
                Text(L10n.render("이 폰에서는 결과를 확인할 수 없어요")).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: RelayMetrics.Spacing.l) {
                Spacer(minLength: 0)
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
                        collection.replyDraftRestore.restore(entry, currentDevice: collection.notificationDeviceID)
                        restored.insert(entry.id)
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
            }.buttonStyle(.borderless).font(.caption)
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
                guard result == .unavailable else { return }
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
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.s) {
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
    private(set) var pending: [Key: String] = [:]
    let restored = PassthroughSubject<Key, Never>()

    static func canRestore(_ entry: NotificationReplyOperation, currentDevice: String?) -> Bool {
        entry.state == .failed && entry.deviceID == currentDevice
    }
    func restore(_ entry: NotificationReplyOperation, currentDevice: String?) {
        guard Self.canRestore(entry, currentDevice: currentDevice) else { return }
        let key = Key(deviceID: entry.deviceID, notificationID: entry.notificationID)
        pending[key] = entry.text
        restored.send(key)
    }
    func take(deviceID: String?, notificationID: String) -> String? {
        guard let deviceID else { return nil }
        return pending.removeValue(forKey: Key(deviceID: deviceID, notificationID: notificationID))
    }
}
