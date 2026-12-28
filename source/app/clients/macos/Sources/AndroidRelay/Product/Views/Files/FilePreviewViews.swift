import AndroidRelayCore
import AppKit
import Combine
import Quartz
import SwiftUI

struct PhoneThumbnailTile: View {
    let recent: RecentContentController
    let item: ProductRecentItem
    let photos: Bool
    let deviceID: String?
    let selected: Bool
    let received: Bool
    @State private var lease: RecentThumbnailLease?
    @State private var state: RecentThumbnailState?

    static func leaseKey(deviceID: String?, item: ProductRecentItem) -> String {
        "\(deviceID ?? "")|\(item.id)|\(item.modifiedAtMilliseconds)|\(item.size)"
    }
    private var leaseKey: String { Self.leaseKey(deviceID: deviceID, item: item) }

    private var retry: (() -> Void)? {
        guard photos else { return nil }
        let recent = recent
        let item = item
        return { recent.retryThumbnail(item) }
    }

    var body: some View {
        Group {
            if photos, let lease {
                LeasedPhoneFileTile(
                    lease: lease, item: item, selected: selected, received: received, state: state, retry: retry)
            } else {
                PhoneFileTile(
                    item: item, image: nil, photos: photos, selected: selected, received: received,
                    thumbnail: photos ? state : nil, retry: retry)
            }
        }
        .onReceive(recent.$thumbnailStates) { states in
            let next = states[item.id]
            if state != next { state = next }
        }
        .onAppear { renewLease() }
        .onChange(of: leaseKey) { _, _ in renewLease() }
    }
    private func renewLease() { if photos { lease = recent.thumbnailLease(item) } }
}

struct PhonePhotoListThumbnail: View {
    let recent: RecentContentController
    let item: ProductRecentItem
    let device: String?
    @State private var lease: RecentThumbnailLease?

    var body: some View {
        Group {
            if let lease { Thumbnail(lease: lease) } else { Image(systemName: "photo") }
        }.frame(width: 32, height: 32).clipShape(RoundedRectangle(cornerRadius: RelayMetrics.Radius.small))
            .accessibilityHidden(true)
            .onChange(of: PhoneThumbnailTile.leaseKey(deviceID: device, item: item), initial: true) { _, _ in
                lease = recent.thumbnailLease(item)
            }
    }

    private struct Thumbnail: View {
        @ObservedObject var lease: RecentThumbnailLease
        var body: some View {
            if let image = lease.image {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
            }
        }
    }
}

private struct LeasedPhoneFileTile: View {
    @ObservedObject var lease: RecentThumbnailLease
    let item: ProductRecentItem
    let selected: Bool
    let received: Bool
    let state: RecentThumbnailState?
    let retry: (() -> Void)?
    var body: some View {
        PhoneFileTile(
            item: item, image: lease.image, photos: true, selected: selected, received: received,
            thumbnail: state, retry: retry)
    }
}

struct PhoneFileTile: View {
    let item: ProductRecentItem
    let image: NSImage?
    let photos: Bool
    let selected: Bool
    let received: Bool
    var thumbnail: RecentThumbnailState? = nil
    var retry: (() -> Void)? = nil
    @State private var hovered = false

    private var failure: RecentThumbnailFailure? {
        image == nil ? ThumbnailFailurePresentation.failure(thumbnail) : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
            if item.isDirectory {
                Image(systemName: "folder.fill").font(.largeTitle).foregroundStyle(Color.accentColor)
                    .frame(maxWidth: .infinity).frame(height: RelayMetrics.Size.fileTileMinimum)
                    .background(
                        Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.small))
            } else {
                ZStack(alignment: .bottom) {
                    Rectangle().fill(Color.secondary.opacity(0.06))
                    if let image {
                        Image(nsImage: image).resizable().scaledToFit().padding(RelayMetrics.Spacing.xxs)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if !FileDisplay.previewable(item) {
                        VStack(spacing: RelayMetrics.Spacing.xs) {
                            Image(systemName: "photo").font(.largeTitle).foregroundStyle(.secondary)
                            Text(verbatim: "SVG").font(.caption2).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let failure {
                        VStack(spacing: RelayMetrics.Spacing.xs) {
                            Image(systemName: "exclamationmark.triangle").font(.title3).foregroundStyle(.secondary)
                            Text(ThumbnailFailurePresentation.message(failure)).font(.caption2).foregroundStyle(
                                .secondary
                            )
                            .multilineTextAlignment(.center).lineLimit(2)
                            if let retry {
                                Button(L10n.render("다시 시도"), action: retry).buttonStyle(RelayActionButtonStyle())
                            }
                        }.padding(RelayMetrics.Spacing.m).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        Image(systemName: FileDisplay.icon(mime: item.mime)).font(.largeTitle).foregroundStyle(
                            .secondary
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if photos && (hovered || selected) {
                        Text(item.name).font(.caption).lineLimit(1).truncationMode(.middle)
                            .padding(RelayMetrics.Spacing.m).frame(maxWidth: .infinity).background(.regularMaterial)
                    }
                    if received {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                            .padding(RelayMetrics.Spacing.m).frame(
                                maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    }
                    if item.mime.baseMIMEType.hasPrefix("video/") {
                        Text(RelayFormat.byteCount(item.size))
                            .font(.caption2).foregroundStyle(.white).padding(RelayMetrics.Spacing.xs).background(
                                .black.opacity(0.7), in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.small)
                            )
                            .padding(RelayMetrics.Spacing.m).frame(
                                maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }.frame(height: RelayMetrics.Size.fileTileMinimum).clipShape(
                    RoundedRectangle(cornerRadius: RelayMetrics.Radius.small))
            }
            if photos {
                Text(RelayFormat.fileModified(item.modifiedAtMilliseconds))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                    Text(item.name).font(.callout).lineLimit(2).truncationMode(.middle)
                    Text(item.isDirectory ? FileDisplay.kind(mime: item.mime) : RelayFormat.byteCount(item.size))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }.frame(maxWidth: .infinity, minHeight: RelayMetrics.Size.fileTileCaption, alignment: .topLeading)
            }
        }
        .padding(RelayMetrics.Spacing.xs).background(
            selected ? Color.accentColor.opacity(0.12) : .clear,
            in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium)
        )
        .overlay(
            RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).strokeBorder(
                selected ? Color.accentColor : .clear, lineWidth: 2)
        )
        .onHover { hovered = $0 }.help(
            failure.map { item.name + ", " + ThumbnailFailurePresentation.message($0) } ?? item.name
        )
        .accessibilityElement(children: .ignore).accessibilityLabel(item.name)
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .modifier(OptionalAccessibilityAction(name: L10n.render("미리보기 다시 불러오기"), action: failure == nil ? nil : retry))
    }

    private var accessibilityValue: String {
        Self.spokenValue(item, received: received, dated: false, thumbnail: image == nil ? thumbnail : nil)
    }

    static func spokenValue(_ item: ProductRecentItem, received: Bool, dated: Bool, thumbnail: RecentThumbnailState?)
        -> String
    {
        [
            FileDisplay.kind(mime: item.mime), dated ? RelayFormat.fileModified(item.modifiedAtMilliseconds) : nil,
            received ? L10n.render("Mac에 저장됨") : nil, ThumbnailFailurePresentation.accessibilityValue(thumbnail),
        ]
        .compactMap { $0 }.joined(separator: ", ")
    }
}

struct QuickLookFileView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView { QLPreviewView(frame: .zero, style: .normal) }
    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) != url as NSURL { view.previewItem = url as NSURL }
    }
    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) { view.close() }
}

struct FilePreviewBar: View {
    let title: String
    let index: Int?
    let count: Int
    let move: (Int) -> Void
    let dismiss: () -> Void
    let closesWithSpace: Bool

    var body: some View {
        HStack(spacing: RelayMetrics.Spacing.m) {
            Button {
                move(-1)
            } label: {
                Image(systemName: "chevron.left").frame(width: 14, height: 18)
            }
            .keyboardShortcut(.leftArrow, modifiers: []).disabled((index ?? 0) == 0)
            .help(L10n.render("이전 항목")).accessibilityLabel(L10n.render("이전 항목"))
            Button {
                move(1)
            } label: {
                Image(systemName: "chevron.right").frame(width: 14, height: 18)
            }
            .keyboardShortcut(.rightArrow, modifiers: []).disabled(index == nil || (index ?? 0) + 1 >= count)
            .help(L10n.render("다음 항목")).accessibilityLabel(L10n.render("다음 항목"))
            Text(title).font(.headline).lineLimit(1).truncationMode(.middle).help(title)
            Spacer()
            if let index {
                Text("\(index + 1) / \(count)").font(.callout).monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
            Button(action: dismiss) {
                Image(systemName: "xmark").frame(width: 28, height: 28).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .background {
                    if closesWithSpace {
                        Button("", action: dismiss).keyboardShortcut(.space, modifiers: []).buttonStyle(.plain).opacity(
                            0
                        ).accessibilityHidden(true)
                    }
                }
                .help(L10n.render("닫기")).accessibilityLabel(L10n.render("닫기"))
        }.padding(.horizontal, RelayMetrics.Spacing.xl).frame(minHeight: 48)
    }
}

struct PhoneFilePreview: View {
    let root: ProductRoot
    let kind: ProductRecentKind
    let ordered: [ProductRecentItem]
    @ObservedObject private var recent: RecentContentController
    @ObservedObject private var queue: FileReceiveQueue
    @ObservedObject private var service: ProductService
    @ObservedObject private var destination: ReceiveDestinationAction
    @State private var receipt: ReceivedFileReceiptState?
    @State private var problem: String?
    @State private var transferID: UUID?
    @State private var requestedFor: String?
    init(root: ProductRoot, kind: ProductRecentKind, ordered: [ProductRecentItem]) {
        self.root = root
        self.kind = kind
        self.ordered = ordered
        recent = root.recentContent
        queue = root.recentContent.receiveQueue
        service = root.service
        destination = root.recentContent.destinationAction
    }
    private var item: ProductRecentItem? { recent.previewItem }
    private var savedURL: URL? {
        if case .available(let url)? = receipt { return url }
        return nil
    }
    private var transfer: FileReceiveTransfer? { transferID.flatMap { id in queue.transfers.first { $0.id == id } } }
    private var checkingFolder: Bool { requestedFor != nil && requestedFor == item?.id }
    static func canCopy(original: URL?, receiving: Bool, reachable: Bool, error: RecentContentController.PreviewError?)
        -> Bool
    {
        original != nil || (reachable && (receiving || error?.canRetry != false))
    }
    private var canDownload: Bool {
        let active = transfer.flatMap { $0.status.isOver ? nil : $0 }
        let reachable =
            active == nil
            ? item.flatMap { recent.receiveDevice(for: [$0], kind: kind) } != nil
            : service.isConnected && service.status?.deviceID == active?.deviceID
        return Self.canDownload(
            active, reachable: reachable, checkingFolder: checkingFolder || destination.state == .resolving)
    }
    static func canDownload(_ transfer: FileReceiveTransfer?, reachable: Bool, checkingFolder: Bool) -> Bool {
        guard let transfer, !transfer.status.isOver else { return reachable && !checkingFolder }
        return FileTransferRowAction.available(
            for: transfer.status, direction: transfer.direction,
            resumable: transfer.resumable, reachable: reachable, saved: transfer.savedURL != nil,
            retryable: transfer.retryable
        ).contains(.resume)
    }
    private var needsFolder: Bool {
        item.map {
            ReceiveDestinationPresentation.needsSelection(
                destination.state, pending: destination.pendingItemID, key: $0.id)
        } ?? false
    }
    private var status: String? {
        if let transfer, !transfer.status.isSettled || transfer.status.needsAttention {
            return ReceiveOutcomePresentation.line(transfer)
        }
        if let problem { return problem }
        if !recent.previewNote.isEmpty { return recent.previewNote }
        if let transfer, transfer.status == .completed {
            return ReceiveOutcomePresentation.note(transfer.registration) ?? ReceiveOutcomePresentation.line(transfer)
        }
        if let transfer { return ReceiveOutcomePresentation.line(transfer) }
        return receipt.flatMap(FileReceiptLedger.problem)
    }

    var body: some View {
        VStack(spacing: 0) {
            FilePreviewBar(
                title: item?.name ?? "", index: ordered.firstIndex { $0.id == item?.id },
                count: ordered.count, move: move, dismiss: recent.dismissPreview,
                closesWithSpace: item?.mime.baseMIMEType.hasPrefix("image/") == true)
            Divider()
            if let url = savedURL ?? recent.previewURL {
                QuickLookFileView(url: url).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if receipt != nil, let item, kind == .files,
                item.mime.baseMIMEType.hasPrefix("audio/") || item.mime.baseMIMEType.hasPrefix("video/")
            {
                PhoneMediaPreviewPane(service: root.service, item: item, kind: kind)
            } else if let item, let image = recent.thumbnailImages[item.id] {
                Image(nsImage: image).resizable().scaledToFit().padding(RelayMetrics.Spacing.xl).frame(
                    maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: RelayMetrics.Spacing.l) {
                    Image(systemName: FileDisplay.icon(mime: item?.mime ?? "")).font(
                        .system(size: RelayMetrics.Size.filePreviewSymbol)
                    ).foregroundStyle(.secondary)
                    Text(item?.name ?? "").font(.headline)
                    if item?.isDirectory == false && item?.mime.baseMIMEType.hasPrefix("image/") == false {
                        Text(L10n.render("다운로드 후 미리볼 수 있어요.")).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                if needsFolder {
                    HStack {
                        Label(problem ?? L10n.render("저장 폴더에 접근할 수 없어요."), systemImage: "folder.badge.questionmark")
                        Spacer()
                        Button(L10n.render("다른 폴더 선택")) { chooseFolder() }
                    }
                } else if let status {
                    Text(status).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let issue = recent.previewError, savedURL == nil {
                    HStack {
                        Label(issue.message, systemImage: "exclamationmark.triangle").foregroundStyle(
                            RelayStatusColor.warning
                        )
                        .fixedSize(horizontal: false, vertical: true)
                        if issue.canRetry {
                            Spacer()
                            Button(L10n.render("다시 시도")) { Task { _ = await recent.originalURL() } }
                                .disabled(recent.previewBusy || !service.isConnected)
                        }
                    }
                }
                HStack(spacing: RelayMetrics.Spacing.m) {
                    if recent.previewBusy || checkingFolder || transfer?.status.isSettled == false {
                        ProgressView().controlSize(.small)
                    }
                    if let item {
                        Text(item.isDirectory ? L10n.render("폴더") : RelayFormat.byteCount(item.size))
                            .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if item?.mime.baseMIMEType.hasPrefix("image/") == true {
                        Button(L10n.render("복사")) { Task { await recent.copyPreview() } }
                            .disabled(
                                recent.previewBusy
                                    || !Self.canCopy(
                                        original: savedURL ?? recent.previewURL,
                                        receiving: transfer?.running == true, reachable: service.isConnected,
                                        error: recent.previewError)
                            )
                    }
                    if savedURL != nil {
                        Button(L10n.render("공유")) { withSavedFile { FileSharingPresenter.show([$0]) } }
                        Button(L10n.render("Finder에서 보기")) {
                            withSavedFile { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
                        }
                    } else if item?.isDirectory == false && !needsFolder {
                        Button(L10n.render("Mac에 받기")) { receive() }.buttonStyle(
                            RelayActionButtonStyle(prominent: true)
                        )
                        .disabled(!canDownload)
                    }
                }
            }.padding(.horizontal, RelayMetrics.Spacing.xl).padding(.vertical, RelayMetrics.Spacing.l)
        }.frame(
            minWidth: RelayMetrics.Size.filePreviewMinimumWidth, idealWidth: RelayMetrics.Size.filePreviewWidth,
            minHeight: RelayMetrics.Size.filePreviewMinimumHeight, idealHeight: RelayMetrics.Size.filePreviewHeight
        )
        .onChange(of: item, initial: true) { _, item in
            transferID = item.flatMap { recent.receiveID(for: $0, kind: kind) }
            receipt = nil
            problem = nil
        }
        .task(id: FilePreviewSource(item: item, transfer: transfer)) {
            guard let item else { return }
            let verified = await queue.receipts.verify(
                root.fileReceiptKey(item, kind: kind), revision: ProductRoot.fileRevision(item))
            guard !Task.isCancelled else { return }
            receipt = verified
            if FilePreviewSource.downloadsOriginal(mime: item.mime, saved: savedURL) { _ = await recent.originalURL() }
        }
    }
    private func withSavedFile(_ action: @escaping @MainActor (URL) -> Void) {
        guard let item else { return }
        let key = root.fileReceiptKey(item, kind: kind)
        Task {
            let state = await queue.receipts.verify(key, revision: ProductRoot.fileRevision(item))
            guard item == recent.previewItem, key == root.fileReceiptKey(item, kind: kind) else { return }
            receipt = state
            if case .available(let url) = state {
                action(url)
            } else {
                problem = FileReceiptLedger.problem(state) ?? L10n.render("저장된 파일 없음")
            }
        }
    }

    private func adjacent(_ offset: Int) -> ProductRecentItem? {
        guard let id = item?.id,
            let next = FilePreviewNavigation.adjacent(to: id, offset: offset, in: ordered.map(\.id))
        else { return nil }
        return ordered.first { $0.id == next }
    }
    private func move(_ offset: Int) { if let next = adjacent(offset) { recent.preview(next, kind: kind) } }
    private func receive() {
        guard let item, !item.isDirectory, canDownload, let device = recent.receiveDevice(for: [item], kind: kind)
        else { return }
        if let transfer, transfer.status == .paused {
            queue.resume(transfer.id)
            return
        }
        transferID = nil
        problem = nil
        requestedFor = item.id
        let kind = kind
        Task {
            defer { if requestedFor == item.id { requestedFor = nil } }
            guard let directory = await destination.directory(for: item.id, purpose: .receive) else { return }
            guard recent.receiveDevice(for: [item], kind: kind) == device else { return }
            switch await root.receiveAfterCheckingDestination([item], kind: kind, into: directory) {
            case .success(let ids):
                guard let id = ids.first else {
                    if recent.previewItem?.id == item.id {
                        problem = queue.notice ?? L10n.render("받지 못했어요. 연결과 저장 폴더를 확인한 뒤 다시 시도해 주세요.")
                    }
                    return
                }
                guard recent.previewItem?.id == item.id else { return }
                transferID = id
            case .failure(let blocked):
                if recent.previewItem?.id == item.id { problem = blocked.issue.message(.receive) }
            }
        }
    }
    private func chooseFolder() {
        do {
            guard try ProductReceiveDestination.choose() != nil else {
                destination.cancel()
                requestedFor = nil
                return
            }
        } catch {
            problem = L10n.render("저장 폴더를 다시 선택해 주세요")
            return
        }
        receive()
    }
}

struct FilePreviewSource: Equatable {
    let item: ProductRecentItem?
    let completedTransfer: UUID?

    init(item: ProductRecentItem?, transfer: FileReceiveTransfer?) {
        self.item = item
        completedTransfer = transfer?.status == .completed ? transfer?.id : nil
    }

    static func downloadsOriginal(mime: String?, saved: URL?) -> Bool {
        saved == nil && mime?.baseMIMEType.hasPrefix("image/") == true
    }
}
