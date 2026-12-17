import AndroidRelayCore
import SwiftUI

struct ArchivedNotificationPresentation: Identifiable, Equatable {
    let id: String
    let appName: String
    let title: String
    let body: String?
    let postedAt: Date
    var delivery: String? = nil
    let actions: [String] = []
    let offersDismiss = false

    init(id: String, appName: String, title: String, body: String?, postedAt: Date, delivery: String? = nil) {
        self.id = id
        self.appName = appName
        self.title = title
        self.body = body
        self.postedAt = postedAt
        self.delivery = delivery
    }
    static func projected(
        _ source: AndroidNotificationSnapshot, customization: NotificationCustomization,
        policy: NotificationPreviewPolicy
    ) -> AndroidNotificationSnapshot {
        source.preview(customization.hideContent ? .hideContent : policy).applying(customization)
    }
    @MainActor init(_ row: ArchivedPhoneNotification, collection: ProductCollections) throws {
        let source = try row.snapshot()
        let shown = Self.projected(
            source, customization: collection.customization(for: source),
            policy: collection.previewPolicy(for: source.packageName))
        self.init(
            id: row.id, appName: shown.appName, title: shown.title,
            body: shown.body.isEmpty ? nil : shown.body,
            postedAt: Date(timeIntervalSince1970: Double(shown.postedAtEpochMilliseconds) / 1000),
            delivery: Self.delivery(row.nativeDeliveryState))
    }

    static func delivery(_ state: NotificationArchiveDeliveryState?) -> String? {
        switch state {
        case .notSubmitted?: L10n.render("Mac 알림 배너를 띄우지 못했어요. 다음 동기화 때 다시 시도해요.")
        case .permissionUnavailable?: L10n.render("Mac 알림이 허용되지 않아 배너를 띄우지 않았어요. 허용되면 다음 동기화 때 다시 시도해요.")
        case .unknown?, .delivered?, .notRepeated?, .unavailable?, nil: nil
        }
    }
}

struct ArchivedNotificationRow: View {
    let row: ArchivedNotificationPresentation
    var deleting = false
    var deleteFailed = false
    var delete: (() -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: RelayMetrics.Spacing.s) {
                Text(row.appName).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if deleting {
                    ProgressView().controlSize(.small)
                } else if let delete {
                    Button(action: delete) { Image(systemName: "trash") }.buttonStyle(.borderless).foregroundStyle(
                        .secondary
                    )
                    .accessibilityLabel(L10n.render("보관한 알림 지우기")).help(L10n.render("보관한 알림 지우기"))
                }
            }
            Text(row.title).font(.body).lineLimit(2)
            if let body = row.body { Text(body).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
            Text(row.postedAt.formatted(date: .omitted, time: .shortened)).font(.caption2).foregroundStyle(.tertiary)
            if let delivery = row.delivery {
                Text(delivery).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if deleteFailed {
                Text(L10n.render("지우지 못했어요. 폰이 연결된 상태에서 다시 시도해 주세요."))
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(RelayMetrics.Spacing.l)
        .background(
            Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium)
        )
        .accessibilityElement(children: .combine)
    }
}

struct ArchivedNotificationLimitNote: View {
    @ObservedObject var retention: NotificationRetentionController
    var body: some View {
        if retention.archiveFull {
            Label(
                L10n.render("Mac의 알림 보관 공간이 가득 찼어요. 지운 만큼 다음 동기화 때 폰에 남은 알림을 옮겨 와요."),
                systemImage: "exclamationmark.circle"
            )
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
