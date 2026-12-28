import AndroidRelayCore
import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct MirrorPictureSize: Equatable, Sendable {
    let width: Int
    let height: Int
    let type: UTType?
    var label: String { "\(width) × \(height) px" }
    static func read(_ data: Data) -> Self? {
        guard !Task.isCancelled,
            let source = CGImageSourceCreateWithData(
                data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
        else { return nil }
        let rotated = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
        return Self(
            width: rotated ? height : width, height: rotated ? width : height,
            type: (CGImageSourceGetType(source) as String?).flatMap(UTType.init))
    }
}

@MainActor final class MirrorClipboardPreviews {
    private var sizes: [String: MirrorPictureSize] = [:]
    private var recency: [String] = []
    var count: Int { sizes.count }
    func load(_ item: ClipboardHistoryItem, history: ClipboardHistoryStore, pixels: Int) async -> (
        NSImage, MirrorPictureSize?
    )? {
        guard !Task.isCancelled, let image = await history.thumbnail(for: item, pixels: pixels), !Task.isCancelled
        else { return nil }
        var size = sizes[item.id]
        if size == nil, let data = try? await history.imageDataInBackground(for: item) {
            let worker = Task.detached(priority: .utility) { MirrorPictureSize.read(data) }
            size = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
        }
        guard !Task.isCancelled, history.items.contains(where: { $0.id == item.id }) else { return nil }
        if let size {
            sizes[item.id] = size
            recency.removeAll { $0 == item.id }
            recency.append(item.id)
            while recency.count > ClipboardHistoryThumbnailCache.defaultCountLimit {
                sizes.removeValue(forKey: recency.removeFirst())
            }
        }
        return (image, size)
    }
}

@MainActor enum MirrorClipboardActions {
    static func copy(
        _ item: ClipboardHistoryItem, history: ClipboardHistoryStore,
        writer: any ClipboardHistoryWriting = SystemClipboardHistoryWriter()
    ) async -> Bool {
        await history.restoreInBackground(item, to: writer)
    }

    static func send(_ item: ClipboardHistoryItem, root: ProductRoot) async -> ClipboardDeliveryResult {
        await send(
            item, history: root.clipboardHistory, service: root.service, images: root.imageClipboard,
            enabled: { canSend(root) })
    }
    static func send(
        _ item: ClipboardHistoryItem, history: ClipboardHistoryStore,
        service: any ImageClipboardTransport, images: ImageClipboardController?,
        enabled: @escaping @MainActor @Sendable () -> Bool
    ) async -> ClipboardDeliveryResult {
        guard enabled(), service.allows(.clipboard), let device = service.status?.deviceID,
            history.itemsIncludingCurrentText.contains(where: { $0.id == item.id })
        else { return .failed }
        let epoch = service.identityEpoch
        let current: @MainActor @Sendable () -> Bool = {
            !Task.isCancelled && enabled() && service.allows(.clipboard)
                && service.status?.deviceID == device && service.identityEpoch == epoch
        }
        let result: ClipboardDeliveryResult
        if item.kind == .image {
            guard let images else { return .locallyRefused(.imageUnavailable) }
            result = await images.deliverImage(
                read: { try await history.imageDataInBackground(for: item) }, isCurrent: current)
        } else {
            guard let text = item.text else { return .failed }
            do {
                result = try await ClipboardManualTextSender.send(
                    text, service: service, deviceID: device, isEnabled: current)
            } catch { return ClipboardManualTextSender.result(for: error) }
        }
        if ClipboardDeliveryPresentation.marksOnPhone(result), current() { history.markSentToPhone(id: item.id) }
        return result
    }
    static func canSend(_ root: ProductRoot) -> Bool {
        root.preferences.policy.permitsClipboard(.macToPhone) && root.service.allows(.clipboard)
    }

    static func bytes(_ item: ClipboardHistoryItem, history: ClipboardHistoryStore) async throws -> Data {
        try Task.checkCancellation()
        guard history.itemsIncludingCurrentText.contains(where: { $0.id == item.id }) else {
            throw ClipboardHistoryStoreError.invalidItem
        }
        if item.kind == .image { return try await history.imageDataInBackground(for: item) }
        return Data((item.text ?? "").utf8)
    }
    static func contentType(_ item: ClipboardHistoryItem) -> UTType {
        item.kind == .image ? (item.imagePasteboardType.flatMap(UTType.init) ?? .image) : .utf8PlainText
    }
    static func provider(_ item: ClipboardHistoryItem, history: ClipboardHistoryStore, imageType: UTType? = nil)
        -> NSItemProvider
    {
        let provider = NSItemProvider()
        let type = imageType ?? contentType(item)
        provider.suggestedName = "Clipboard" + (type.preferredFilenameExtension.map { "." + $0 } ?? "")
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { completion in
            let progress = Progress(totalUnitCount: 1)
            let task = Task { @MainActor in
                do {
                    let data = try await bytes(item, history: history)
                    try Task.checkCancellation()
                    completion(data, nil)
                    progress.completedUnitCount = 1
                } catch { completion(nil, error) }
            }
            progress.cancellationHandler = { task.cancel() }
            return progress
        }
        return provider
    }

    static func previewFile(_ item: ClipboardHistoryItem, history: ClipboardHistoryStore) async throws -> URL {
        guard !item.isSensitiveText else { throw ClipboardHistoryStoreError.invalidItem }
        let data = try await bytes(item, history: history)
        let type = contentType(item)
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let folder = AppTemporaryFiles.url(prefix: "Relay-Mirror-Preview-")
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let suffix =
                type.preferredFilenameExtension ?? MirrorPictureSize.read(data)?.type?.preferredFilenameExtension
            let url = folder.appendingPathComponent("Clipboard" + (suffix.map { "." + $0 } ?? ""))
            do {
                try data.write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                try Task.checkCancellation()
                return url
            } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        }
        let url = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
        if Task.isCancelled {
            await removePreview(url)
            throw CancellationError()
        }
        return url
    }
    static func removePreview(_ url: URL) async {
        await Task.detached(priority: .utility) {
            _ = try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }.value
    }
}

struct MirrorDrawerClipboardState: View {
    @ObservedObject var history: ClipboardHistoryStore
    var body: some View {
        if ClipboardHistoryLoadNotice.notice(for: history.loadState) != nil {
            ClipboardHistoryLoadBanner(history: history, compact: true).padding(RelayMetrics.Spacing.l)
        } else if history.loadState == .loading && history.itemsIncludingCurrentText.isEmpty {
            ProgressView(L10n.render("기록을 불러오는 중")).controlSize(.small).padding(RelayMetrics.Spacing.l)
        } else if history.itemsIncludingCurrentText.isEmpty {
            Text(L10n.render("클립보드 기록이 없어요")).font(.callout).foregroundStyle(.secondary).padding(
                RelayMetrics.Spacing.xl)
        }
    }
}

@MainActor final class MirrorClipboardRequests: ObservableObject {
    @Published private(set) var busy: Set<String> = []
    @Published private(set) var notices: [String: String] = [:]

    func clearNotice(_ id: String) { notices[id] = nil }

    func retain(_ ids: Set<String>) {
        notices = notices.filter { ids.contains($0.key) }
        busy.formIntersection(ids)
    }

    func run(_ item: ClipboardHistoryItem, send: Bool, root: ProductRoot) {
        run(item.id) {
            if send {
                return ClipboardDeliveryPresentation.message(await MirrorClipboardActions.send(item, root: root))
            }
            let copied = await MirrorClipboardActions.copy(item, history: root.clipboardHistory)
            return copied ? L10n.render("복사됨") : L10n.render("복사하지 못했어요. 다시 시도해 주세요.")
        }
    }

    func run(_ id: String, _ action: @escaping @MainActor () async -> String) {
        guard !busy.contains(id) else { return }
        busy.insert(id)
        notices[id] = nil
        Task { [weak self] in
            let notice = await action()
            guard let self, busy.remove(id) != nil else { return }
            notices[id] = notice
        }
    }
}

struct MirrorDrawerClipboardItem: View {
    let item: ClipboardHistoryItem
    let root: ProductRoot
    let previews: MirrorClipboardPreviews
    @ObservedObject var requests: MirrorClipboardRequests
    let canSend: Bool
    @Environment(\.displayScale) private var scale
    @FocusState private var focused: Bool
    @State private var image: NSImage?
    @State private var size: MirrorPictureSize?
    @State private var failed = false
    @State private var previewing = false
    private var busy: Bool { requests.busy.contains(item.id) }
    private var notice: String { requests.notices[item.id] ?? "" }
    private var pixels: Int { Int((RelayMetrics.Size.mirrorDrawerWidth * scale).rounded(.up)) }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MirrorDrawerRow(
                title: item.kind == .image ? L10n.render("이미지") : L10n.render("텍스트"),
                bodyText: item.previewText ?? size?.label ?? (image == nil ? "" : L10n.render("이미지 크기 정보 없음")),
                symbol: item.kind == .image ? "photo" : "doc.on.clipboard",
                date: item.createdAt, image: image, pictureExpected: item.kind == .image, pictureFailed: failed,
                selectableText: false)
            ViewThatFits(in: .horizontal) {
                HStack { itemButtons }
                VStack(alignment: .leading) { itemButtons }
            }.controlSize(.small).disabled(busy).padding(.horizontal, RelayMetrics.Spacing.l)
            if !notice.isEmpty {
                Text(notice).font(.caption).padding(.horizontal, RelayMetrics.Spacing.l)
                    .task(id: notice) {
                        do { try await Task.sleep(for: MenuBarPolicy.feedbackDuration) } catch { return }
                        requests.clearNotice(item.id)
                    }
            }
        }.padding(.bottom, RelayMetrics.Spacing.m)
            .contentShape(Rectangle()).focusable().focused($focused)
            .onTapGesture(count: 2) {
                focused = true
                previewing = true
            }
            .onTapGesture { focused = true }
            .onKeyPress(.space) {
                previewing = true
                return .handled
            }
            .contextMenu {
                Button(L10n.render("Mac에 복사")) { run(send: false) }
                Button(L10n.render("폰으로 보내기")) { run(send: true) }
                    .disabled(!canSend || busy)
                Button(L10n.render("훑어보기")) { previewing = true }
            }
            .onDrag { MirrorClipboardActions.provider(item, history: root.clipboardHistory, imageType: size?.type) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(item.previewText ?? L10n.render("이미지") + " " + (size?.label ?? ""))
            .accessibilityAction(named: Text(L10n.render("Mac에 복사"))) { run(send: false) }
            .accessibilityActions {
                if canSend && !busy { Button(L10n.render("폰으로 보내기")) { run(send: true) } }
            }
            .accessibilityAction(named: Text(L10n.render("훑어보기"))) { previewing = true }
            .task(id: pixels) {
                image = nil
                size = nil
                failed = false
                guard item.kind == .image else { return }
                let value = await previews.load(item, history: root.clipboardHistory, pixels: pixels)
                guard !Task.isCancelled else { return }
                image = value?.0
                size = value?.1
                failed = value == nil
            }
            .onDisappear {
                image = nil
                previewing = false
            }
            .sheet(isPresented: $previewing) { MirrorClipboardQuickLook(item: item, history: root.clipboardHistory) }
    }
    @ViewBuilder private var itemButtons: some View {
        Button(L10n.render("Mac에 복사")) { run(send: false) }
        Button(L10n.render("폰으로 보내기")) { run(send: true) }
            .disabled(!canSend || busy)
        Button {
            previewing = true
        } label: {
            Image(systemName: "doc.text.magnifyingglass")
        }
        .help(L10n.render("훑어보기")).accessibilityLabel(L10n.render("훑어보기"))
    }
    private func run(send: Bool) { requests.run(item, send: send, root: root) }
}

private struct MirrorClipboardQuickLook: View {
    let item: ClipboardHistoryItem
    let history: ClipboardHistoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var url: URL?
    @State private var failed = false
    var body: some View {
        VStack {
            if item.isSensitiveText {
                Text(item.previewText ?? "")
            } else if let url {
                QuickLookFileView(url: url)
            } else if failed {
                Text(L10n.render("미리보기를 불러오지 못했어요"))
            } else {
                ProgressView()
            }
            Button(L10n.render("닫기")) { dismiss() }.relayCancelAction()
        }.padding(RelayMetrics.Spacing.l)
            .frame(
                width: RelayMetrics.Size.clipboardEditorIdealWidth, height: RelayMetrics.Size.clipboardEditorIdealHeight
            )
            .task {
                guard !item.isSensitiveText else { return }
                do { url = try await MirrorClipboardActions.previewFile(item, history: history) } catch {
                    if !Task.isCancelled { failed = true }
                }
            }
            .onDisappear {
                if let url { Task { await MirrorClipboardActions.removePreview(url) } }
                url = nil
            }
    }
}
