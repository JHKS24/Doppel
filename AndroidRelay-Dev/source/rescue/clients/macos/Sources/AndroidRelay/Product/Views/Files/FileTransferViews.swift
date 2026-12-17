import AndroidRelayCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct FileWorkspaceSearch: ViewModifier {
    let enabled: Bool
    @Binding var text: String
    let prompt: String
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.toolbarSearch(text: $text, prompt: prompt) } else { content }
    }
}

struct FileTransfersButton: View {
    let root: ProductRoot
    @ObservedObject private var queue: FileReceiveQueue
    @ObservedObject private var service: ProductService
    @State private var presented = false
    init(root: ProductRoot) {
        self.root = root
        queue = root.recentContent.receiveQueue
        service = root.service
    }
    var body: some View {
        Button {
            presented.toggle()
        } label: {
            ZStack {
                Circle().stroke(.secondary.opacity(0.2), lineWidth: 2)
                if let active = queue.active {
                    Circle().trim(from: 0, to: max(0.04, active.progress))
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                Image(systemName: "arrow.up.arrow.down").font(.caption2.weight(.semibold))
            }
            .frame(width: RelayMetrics.Size.iconLarge, height: RelayMetrics.Size.iconLarge)
            .overlay(alignment: .topTrailing) {
                if queue.unresolvedCount > 0 {
                    Circle().fill(RelayStatusColor.warning).frame(
                        width: RelayMetrics.Spacing.s, height: RelayMetrics.Spacing.s)
                }
            }
        }
        .help(L10n.render("파일 전송 보기"))
        .accessibilityLabel(L10n.render("파일 전송 보기"))
        .accessibilityValue(summary)
        .popover(isPresented: $presented) { FileTransfersPopover(root: root, queue: queue, service: service) }
    }

    private var summary: String {
        var parts: [String] = []
        if queue.waitingCount > 0 { parts.append(L10n.render("\(queue.waitingCount)개 대기 중")) }
        if queue.unresolvedCount > 0 { parts.append(L10n.render("확인이 필요한 전송 \(queue.unresolvedCount)개")) }
        return parts.joined(separator: ", ")
    }
}

private struct FileTransfersPopover: View {
    let root: ProductRoot
    @ObservedObject var queue: FileReceiveQueue
    @ObservedObject var service: ProductService
    var body: some View {
        VStack(alignment: .leading, spacing: RelayMetrics.Spacing.l) {
            HStack(spacing: RelayMetrics.Spacing.l) {
                Text(queue.waitingCount > 0 ? L10n.render("\(queue.waitingCount)개 대기 중") : L10n.render("파일 전송"))
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                if queue.hasHistory {
                    Button(L10n.render("완료한 전송 지우기")) { queue.clearCompleted() }.buttonStyle(.borderless).font(.caption)
                }
            }
            if let notice = queue.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
            if queue.transfers.isEmpty {
                Text(L10n.render("파일 전송 기록이 없어요")).foregroundStyle(.secondary).padding(
                    .vertical, RelayMetrics.Spacing.xl)
            } else {
                ScrollView {
                    LazyVStack(spacing: RelayMetrics.Spacing.l) {
                        ForEach(queue.transfers.reversed()) { transfer in
                            FileTransferStatusRow(
                                transfer: transfer,
                                reachable: service.isConnected && service.status?.deviceID == transfer.deviceID
                            ) { perform($0, transfer) }
                            Divider()
                        }
                    }
                }.frame(maxHeight: RelayMetrics.Size.filePopoverHeight)
            }
        }.padding(RelayMetrics.Spacing.xl).frame(idealWidth: RelayMetrics.Size.filePopoverWidth)
    }

    private func perform(_ action: FileTransferRowAction, _ transfer: FileReceiveTransfer) {
        switch action {
        case .cancel: queue.cancel(transfer.id)
        case .resume: queue.resume(transfer.id)
        case .recheck: queue.recheck(transfer.id)
        case .recoverRecords: Task { await queue.recoverDamagedRecords() }
        case .retry: queue.retry(transfer.id)
        case .reveal: if let url = transfer.savedURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        case .chooseFolder:
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.prompt = L10n.render("Mac에 받기")
            let queue = queue
            let id = transfer.id
            panel.begin { response in
                guard response == .OK, let url = panel.url else { return }
                queue.retry(id, into: url)
            }
        }
    }
}

private struct FileTransferStatusRow: View {
    let transfer: FileReceiveTransfer
    let reachable: Bool
    let perform: (FileTransferRowAction) -> Void
    @State private var verifiedSavedURL: URL?
    var body: some View {
        FileTransferRow(
            transfer: transfer,
            actions: FileTransferRowAction.available(
                for: transfer.status, direction: transfer.direction,
                resumable: transfer.resumable, reachable: reachable,
                saved: transfer.savedURL != nil && verifiedSavedURL == transfer.savedURL, retryable: transfer.retryable),
            perform: perform
        )
        .task(id: transfer.savedURL) {
            verifiedSavedURL = nil
            guard let url = transfer.savedURL else { return }
            let exists = try? await BackgroundWork.run { FileManager.default.fileExists(atPath: url.path) }
            guard !Task.isCancelled else { return }
            if exists == true { verifiedSavedURL = url }
        }
    }
}

private struct FileTransferRow: View {
    let transfer: FileReceiveTransfer
    let actions: [FileTransferRowAction]
    let perform: (FileTransferRowAction) -> Void
    var body: some View {
        HStack(alignment: .top, spacing: RelayMetrics.Spacing.l) {
            Image(systemName: transfer.direction == .receive ? "arrow.down.doc" : "arrow.up.doc")
                .foregroundStyle(failed ? AnyShapeStyle(RelayStatusColor.warning) : AnyShapeStyle(.secondary))
                .frame(width: RelayMetrics.Size.iconMedium)
                .accessibilityLabel(
                    transfer.direction == .receive ? L10n.render("Mac으로 받는 파일") : L10n.render("폰으로 보내는 파일"))
            VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
                Text(transfer.name).lineLimit(1).truncationMode(.middle)
                progress
                Text(
                    FileTransferRowText.detail(
                        transfer.status, direction: transfer.direction, remainingSeconds: transfer.remainingSeconds)
                )
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if transfer.status == .completed, let note = ReceiveOutcomePresentation.note(transfer.registration) {
                    Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if !inline.isEmpty {
                    HStack(spacing: RelayMetrics.Spacing.l) {
                        ForEach(inline, id: \.self) { action in
                            Button(action.title(transfer.direction)) { perform(action) }
                        }
                    }.buttonStyle(.link).font(.caption)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if actions.contains(.reveal) {
                Button {
                    perform(.reveal)
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .help(L10n.render("Finder에서 보기")).accessibilityLabel(L10n.render("Finder에서 보기"))
            } else if actions.contains(.cancel) {
                Button {
                    perform(.cancel)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .help(L10n.render("취소")).accessibilityLabel(L10n.render("취소"))
            }
        }.buttonStyle(.borderless)
    }

    private var inline: [FileTransferRowAction] { actions.filter { $0 != .cancel && $0 != .reveal } }
    private var failed: Bool {
        if case .failed = transfer.status { return true }
        return false
    }

    @ViewBuilder private var progress: some View {
        switch transfer.status {
        case .transferring(_, let total?) where total > 0: ProgressView(value: transfer.progress)
        case .preparing, .transferring, .confirming, .rechecking: ProgressView().progressViewStyle(.linear)
        default: EmptyView()
        }
    }
}

struct PhoneFileDropZone: View {
    let root: ProductRoot
    @ObservedObject private var sender: PhoneFileSender
    @State private var count = 0
    init(root: ProductRoot) {
        self.root = root
        sender = root.recentContent.fileSender
    }
    var body: some View {
        VStack(spacing: RelayMetrics.Spacing.m) {
            Image(systemName: "arrow.up.doc").font(.title2)
            Text(count > 0 ? L10n.render("\(count)개를 폰에 보내기") : L10n.render("파일을 끌어 놓으면 폰의 다운로드 폴더로 보내요"))
                .font(.callout)
        }
        .foregroundStyle(count > 0 ? Color.accentColor : .secondary)
        .frame(maxWidth: .infinity, minHeight: RelayMetrics.Size.fileDropZone)
        .background(Color.accentColor.opacity(count > 0 ? 0.09 : 0.02))
        .overlay(
            RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).strokeBorder(
                count > 0 ? Color.accentColor : Color.secondary.opacity(0.35),
                style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        )
        .onDrop(of: [.fileURL], delegate: PhoneFileDropDelegate(root: root, sender: sender, count: $count))
        .accessibilityLabel(L10n.render("폰으로 파일 보내기"))
    }
}

struct PhoneFolderNotice: View {
    enum Reason { case update, sharingDisabled, unavailable, readOnly }

    let reason: Reason
    let refresh: () -> Void
    @State private var help = false

    private var message: String {
        switch reason {
        case .update: L10n.render("이 폴더에 저장하려면 폰 앱을 업데이트해 주세요.")
        case .sharingDisabled: L10n.render("앨범에 저장하려면 파일 공유를 켜 주세요.")
        case .unavailable: L10n.render("폴더 쓰기 권한을 확인하지 못했어요.")
        case .readOnly: L10n.render("이 폴더에 저장하려면 폰에서 쓰기 권한을 허용해 주세요.")
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock").foregroundStyle(RelayStatusColor.warning)
                .frame(width: 18).accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                Text(message).fixedSize()
                Text(reason == .readOnly ? L10n.render("쓰기 권한이 필요해요.") : message)
                    .fixedSize(horizontal: false, vertical: true)
            }.foregroundStyle(RelayStatusColor.warningText)
            Spacer(minLength: 8)
            switch reason {
            case .update: EmptyView()
            case .sharingDisabled:
                Button(L10n.render("공유 설정")) { SettingsNavigator.open(feature: .files) }
            case .unavailable:
                Button(L10n.render("다시 확인"), action: refresh)
            case .readOnly:
                Button {
                    help.toggle()
                } label: {
                    Text(L10n.render("설정 방법")).fontWeight(.medium).foregroundStyle(RelayStatusColor.warning)
                        .padding(.horizontal, 10).frame(minHeight: 28)
                        .background(RelayStatusColor.warning.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(RelayStatusColor.warningBorder))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .popover(isPresented: $help) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(L10n.render("폰에서 쓰기 권한 허용")).font(.headline)
                            Text(
                                L10n.render("폰에서 파일 공유 설정을 열고 이 폴더를 다시 선택해 주세요. 쓰기가 허용되면 이곳에 파일을 보내거나 새 폴더를 만들 수 있어요.")
                            )
                            .fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Spacer()
                                Button(L10n.render("닫기")) { help = false }
                                Button(L10n.render("다시 확인")) {
                                    help = false
                                    refresh()
                                }
                                .buttonStyle(.borderedProminent).tint(.accentColor)
                            }
                        }.padding(18).frame(width: 340).font(.body).buttonStyle(.bordered).tint(.accentColor)
                    }
            }
        }.font(.callout).buttonStyle(.bordered).tint(RelayStatusColor.warning)
            .padding(.horizontal, RelayMetrics.Size.fileEdge).padding(.vertical, 9)
            .background(RelayStatusColor.warningFill)
            .overlay(alignment: .top) { Rectangle().fill(RelayStatusColor.warningBorder).frame(height: 1) }
            .overlay(alignment: .bottom) { Rectangle().fill(RelayStatusColor.warningBorder).frame(height: 1) }
    }
}

struct PhoneFileDropModifier: ViewModifier {
    let root: ProductRoot
    @ObservedObject var sender: PhoneFileSender
    let enabled: Bool
    let folderToken: String?
    let destination: String
    @State private var count = 0
    func body(content: Content) -> some View {
        content.contentShape(Rectangle())
            .overlay {
                if count > 0 && enabled {
                    Rectangle().fill(Color.accentColor.opacity(0.10))
                        .overlay(Rectangle().strokeBorder(Color.accentColor, lineWidth: 2))
                        .overlay(alignment: .bottom) {
                            Label(destination, systemImage: "arrow.down.doc")
                                .font(.headline).lineLimit(1).truncationMode(.middle)
                                .padding(.horizontal, 16).padding(.vertical, 10)
                                .background(
                                    .regularMaterial, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium)
                                )
                                .padding()
                        }.allowsHitTesting(false)
                }
            }
            .onDrop(
                of: [.fileURL],
                delegate: PhoneFileDropDelegate(
                    root: root, sender: sender,
                    enabled: enabled, folderToken: folderToken, count: $count))
    }
}

private struct PhoneFileDropDelegate: DropDelegate {
    let root: ProductRoot
    let sender: PhoneFileSender
    var enabled = true
    var folderToken: String? = nil
    @Binding var count: Int
    func validateDrop(info: DropInfo) -> Bool {
        enabled && sender.canSend(root: root) && info.hasItemsConforming(to: [.fileURL])
    }
    func dropEntered(info: DropInfo) { count = enabled ? info.itemProviders(for: [.fileURL]).count : 0 }
    func dropExited(info: DropInfo) { count = 0 }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? .copy : .forbidden)
    }
    func performDrop(info: DropInfo) -> Bool {
        count = 0
        guard validateDrop(info: info), let device = root.service.status?.deviceID else { return false }
        let root = root
        let queue = root.recentContent.receiveQueue
        sender.bind(queue)
        let session = FileTransferSession(root: root, target: device, feature: .files, folderToken: folderToken)
        var accepted = false
        for provider in info.itemProviders(for: [.fileURL]) {
            guard let id = queue.reserve(direction: .send, name: L10n.render("끌어 놓은 파일"), deviceID: device) else {
                break
            }
            accepted = true
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                let url = data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                Task { @MainActor in
                    guard let url, url.isFileURL else {
                        queue.reject(id, issue: .provider)
                        return
                    }
                    if let issue = FileSendAdmission.issue(url) {
                        queue.reject(id, issue: issue, name: url.lastPathComponent)
                        return
                    }
                    queue.resolve(id, root.sendJob(url, session: session))
                }
            }
        }
        return accepted
    }
}

enum FileDisplay {
    static func previewable(_ item: ProductRecentItem) -> Bool {
        let name = item.name.lowercased()
        return item.mime.lowercased() != "image/svg+xml" && !name.hasSuffix(".svg") && !name.hasSuffix(".svgz")
    }
    static func icon(mime: String) -> String {
        if mime == "vnd.android.document/directory" { return "folder" }
        if mime.hasPrefix("image/") { return "photo" }
        if mime.hasPrefix("video/") { return "video" }
        if mime.hasPrefix("audio/") { return "waveform" }
        return "doc"
    }
    static func kind(mime: String) -> String {
        if mime == "vnd.android.document/directory" { return L10n.render("폴더") }
        if mime.hasPrefix("image/") { return L10n.render("이미지") }
        if mime.hasPrefix("video/") { return L10n.render("동영상") }
        if mime.hasPrefix("audio/") { return L10n.render("오디오") }
        switch mime {
        case "application/vnd.ms-excel", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet":
            return L10n.render("스프레드시트")
        case "application/vnd.ms-powerpoint",
            "application/vnd.openxmlformats-officedocument.presentationml.presentation":
            return L10n.render("프레젠테이션")
        default: break
        }
        return UTType(mimeType: mime)?.localizedDescription ?? L10n.render("파일")
    }
}

@MainActor enum FileSharingPresenter {
    private static var picker: NSSharingServicePicker?
    static func show(_ urls: [URL]) {
        guard !urls.isEmpty, let view = NSApp.keyWindow?.contentView else { return }
        let picker = NSSharingServicePicker(items: urls)
        self.picker = picker
        picker.show(
            relativeTo: NSRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1),
            of: view, preferredEdge: .minY)
    }
}
