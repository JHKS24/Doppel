import AndroidRelayCore
import AppKit
import SwiftUI

extension AndroidNotificationSnapshot {
    var requestsDrawerPicture: Bool { hasExpandedContent != false && fieldsV2?.imageStatus != .absent }
}

struct MirrorDrawerNotificationItem: View {
    let item: AndroidNotificationSnapshot
    let collections: ProductCollections
    @ObservedObject var service: ProductService
    @Environment(\.displayScale) private var scale
    @State private var image: NSImage?
    @State private var failed = false
    @State private var hasPicture = false
    @StateObject private var observation: NotificationRowObservation

    var onOpen: (() -> Void)? = nil

    init(
        item: AndroidNotificationSnapshot, collections: ProductCollections, service: ProductService,
        onOpen: (() -> Void)? = nil
    ) {
        self.item = item
        self.collections = collections
        self.onOpen = onOpen
        _service = ObservedObject(wrappedValue: service)
        _observation = StateObject(
            wrappedValue: NotificationRowObservation(
                id: item.id, collection: collections,
                packageName: item.packageName, hasPrivacyMetadata: item.fieldsV2 != nil))
    }

    @State private var loadTicket = UUID()

    private struct Request: Equatable {
        let item: AndroidNotificationSnapshot
        let device: String?
        let epoch: Int
        let pixels: Int
        let paused: Bool
        let privacy: NotificationContentPrivacy
        let scope: ProductCollections.NotificationDetailScope
        var owner: NotificationRenderOwner {
            .init(item: item, scope: scope, privacy: privacy, attempt: epoch)
        }
    }
    private var request: Request {
        .init(
            item: item, device: service.status?.deviceID, epoch: service.identityEpoch,
            pixels: Int((RelayMetrics.Size.mirrorDrawerWidth * scale).rounded(.up)),
            paused: service.notificationUpdatesPaused,
            privacy: observation.privacy, scope: collections.notificationDetailScope)
    }
    @State private var publishedOwner: NotificationRenderOwner?

    private func stillCurrent(_ captured: Request) -> Bool {
        captured.privacy.permitsDetail && captured == request && observation.privacy.permitsDetail
            && collections.permitsNotificationDetail(captured.item.id)
            && collections.notifications.first(where: { $0.id == captured.item.id }) == captured.item
    }
    var body: some View {
        let allowed = observation.privacy.permitsDetail && request.owner.owns(publishedOwner)
        Button {
            onOpen?()
        } label: {
            MirrorDrawerRow(
                title: item.appName,
                bodyText: [item.title, item.body, item.ownReplyLine ?? ""].filter { !$0.isEmpty }.joined(
                    separator: "\n"), symbol: "bell",
                date: Date(timeIntervalSince1970: Double(item.postedAtEpochMilliseconds) / 1000),
                image: allowed ? image : nil, pictureExpected: allowed && hasPicture, pictureFailed: allowed && failed,
                selectableText: onOpen == nil
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(onOpen == nil)
        .help(L10n.render("알림 열기"))
        .task(id: request) {
            if request.owner.owns(publishedOwner), image != nil { return }
            let ticket = UUID()
            loadTicket = ticket
            let captured = request
            let live = { !Task.isCancelled && loadTicket == ticket }
            let current = { live() && stillCurrent(captured) && collections.notificationDetailScope == captured.scope }
            publishedOwner = nil
            image = nil
            failed = false
            hasPicture = false
            guard live(), captured.privacy.permitsDetail, !captured.paused, captured.device != nil,
                item.requestsDrawerPicture
            else { return }
            do {
                let detail = try await collections.notificationDetail(captured.item.id)
                guard current() else { return }
                if detail.png.isEmpty {
                    let state = NotificationDetailImageState.resolve(
                        status: detail.imageStatus, hasBytes: false, decoded: false)
                    publishedOwner = captured.owner
                    hasPicture = state.canRetry
                    failed = state.canRetry
                    return
                }
                publishedOwner = captured.owner
                hasPicture = true
                let decoded = await NotificationImageDecoder.decode(detail.png, maxPixels: captured.pixels)
                guard current() else { return }
                image = decoded
                failed = decoded == nil
            } catch ProductCollections.NotificationDetailError.previewRestricted {
                guard live() else { return }
                publishedOwner = nil
                image = nil
                failed = false
                hasPicture = false
            } catch {
                guard current() else { return }
                publishedOwner = captured.owner
                hasPicture = true
                failed = true
            }
        }
        .onChange(of: observation.privacy) { _, privacy in
            if !privacy.permitsDetail {
                loadTicket = UUID()
                image = nil
                failed = false
                hasPicture = false
            }
        }
        .onDisappear {
            loadTicket = UUID()
            image = nil
        }
    }
}

enum MirrorDrawerMessagePicture {
    static func attachment(thread: AndroidMessageThread, messages: [AndroidTextMessage]) -> AndroidMessageAttachment? {
        messages.first { $0.threadID == thread.id && $0.sentAtEpochMilliseconds == thread.updatedAtEpochMilliseconds }?
            .attachments?.first(where: \.isImage)
    }
}

struct MirrorDrawerMessageItem: View {
    @AppStorage(MessagePrivacy.key) private var hidePreviews = false
    let item: AndroidMessageThread
    @ObservedObject var phone: ProductPhoneModel
    @ObservedObject var service: ProductService
    let onOpen: () -> Void
    @State private var image: NSImage?
    @State private var failed = false
    private var attachment: AndroidMessageAttachment? {
        hidePreviews ? nil : MirrorDrawerMessagePicture.attachment(thread: item, messages: phone.messages)
    }
    private var key: MessageThumbnailPipeline.Key? {
        guard let attachment, let device = service.status?.deviceID else { return nil }
        return .init(device: device, attachment: attachment.id, name: attachment.name, mime: attachment.mime)
    }
    var body: some View {
        Button(action: onOpen) {
            MirrorDrawerRow(
                title: item.displayName, bodyText: MessagePrivacy.preview(item.shownMessage, hidden: hidePreviews),
                symbol: "message",
                date: Date(timeIntervalSince1970: Double(item.updatedAtEpochMilliseconds) / 1000),
                image: hidePreviews ? nil : image, pictureExpected: attachment != nil,
                pictureFailed: !hidePreviews && failed,
                selectableText: false
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.render("문자 보기"))
        .task(id: key) {
            image = nil
            failed = false
            guard !Task.isCancelled, let captured = key else { return }
            let epoch = service.identityEpoch
            do {
                let decoded = try await phone.messageThumbnails.thumbnail(for: captured) {
                    try Task.checkCancellation()
                    return try await MMSAttachmentData.load(
                        id: captured.attachment, service: service, target: captured.device)
                }
                guard !Task.isCancelled, key == captured, epoch == service.identityEpoch else { return }
                image = NSImage(cgImage: decoded.image, size: .zero)
            } catch {
                if !Task.isCancelled, key == captured { failed = true }
            }
        }
        .onDisappear { image = nil }
    }
}
