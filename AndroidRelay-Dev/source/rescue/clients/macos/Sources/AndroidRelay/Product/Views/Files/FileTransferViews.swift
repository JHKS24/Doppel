import AndroidRelayCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct FileWorkspaceSearch: ViewModifier {
  let enabled: Bool
  @Binding var text: String
  let prompt: String
  @ViewBuilder func body(content: Content) -> some View {
    if enabled { content.searchable(text: $text, placement: .toolbar, prompt: prompt) }
    else { content }
  }
}

struct FileTransfersButton: View {
  let root: ProductRoot
  @ObservedObject private var queue: FileReceiveQueue
  @ObservedObject private var service: ProductService
  @State private var presented = false
  init(root: ProductRoot) { self.root = root; queue = root.recentContent.receiveQueue; service = root.service }
  var body: some View {
    Button { presented.toggle() } label: {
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
          Circle().fill(RelayStatusColor.warning).frame(width: RelayMetrics.Spacing.s, height: RelayMetrics.Spacing.s)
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
        Text(L10n.render("파일 전송 기록이 없어요")).foregroundStyle(.secondary).padding(.vertical, RelayMetrics.Spacing.xl)
      } else {
        ScrollView {
          LazyVStack(spacing: RelayMetrics.Spacing.l) {
            ForEach(queue.transfers.reversed()) { transfer in
              FileTransferStatusRow(transfer: transfer,
                reachable: service.isConnected && service.status?.deviceID == transfer.deviceID) { perform($0, transfer) }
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
      panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
      panel.prompt = L10n.render("Mac에 받기")
      let queue = queue, id = transfer.id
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
    FileTransferRow(transfer: transfer,
      actions: FileTransferRowAction.available(for: transfer.status, direction: transfer.direction,
        resumable: transfer.resumable, reachable: reachable,
        saved: transfer.savedURL != nil && verifiedSavedURL == transfer.savedURL, retryable: transfer.retryable),
      perform: perform)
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
        .accessibilityLabel(transfer.direction == .receive ? L10n.render("Mac으로 받는 파일") : L10n.render("폰으로 보내는 파일"))
      VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xs) {
        Text(transfer.name).lineLimit(1).truncationMode(.middle)
        progress
        Text(FileTransferRowText.detail(transfer.status, direction: transfer.direction, remainingSeconds: transfer.remainingSeconds))
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if transfer.status == .completed, let note = ReceiveOutcomePresentation.note(transfer.registration) {
          Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if !inline.isEmpty {
          HStack(spacing: RelayMetrics.Spacing.l) {
            ForEach(inline, id: \.self) { action in Button(action.title(transfer.direction)) { perform(action) } }
          }.buttonStyle(.link).font(.caption)
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
      if actions.contains(.reveal) {
        Button { perform(.reveal) } label: { Image(systemName: "magnifyingglass") }
          .help(L10n.render("Finder에서 보기")).accessibilityLabel(L10n.render("Finder에서 보기"))
      } else if actions.contains(.cancel) {
        Button { perform(.cancel) } label: { Image(systemName: "xmark.circle.fill") }
          .help(L10n.render("취소")).accessibilityLabel(L10n.render("취소"))
      }
    }.buttonStyle(.borderless)
  }

  private var inline: [FileTransferRowAction] { actions.filter { $0 != .cancel && $0 != .reveal } }
  private var failed: Bool { if case .failed = transfer.status { return true }; return false }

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
  init(root: ProductRoot) { self.root = root; sender = root.recentContent.fileSender }
  var body: some View {
    VStack(spacing: RelayMetrics.Spacing.m) {
      Image(systemName: "arrow.up.doc").font(.title2)
      Text(count > 0 ? L10n.render("\(count)개를 폰에 보내기") : L10n.render("파일을 끌어 놓으면 폰의 다운로드 폴더로 보내요"))
        .font(.callout)
    }
    .foregroundStyle(count > 0 ? Color.accentColor : .secondary)
    .frame(maxWidth: .infinity, minHeight: RelayMetrics.Size.fileDropZone)
    .background(Color.accentColor.opacity(count > 0 ? 0.09 : 0.02))
    .overlay(RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).strokeBorder(
      count > 0 ? Color.accentColor : Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    .onDrop(of: [.fileURL], delegate: PhoneFileDropDelegate(root: root, sender: sender, count: $count))
    .accessibilityLabel(L10n.render("폰으로 파일 보내기"))
  }
}

struct PhoneFileDropModifier: ViewModifier {
  let root: ProductRoot
  @ObservedObject var sender: PhoneFileSender
  var enabled = true
  @State private var count = 0
  func body(content: Content) -> some View {
    content
      .overlay {
        if count > 0 {
          ZStack {
            RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).fill(.regularMaterial)
            RoundedRectangle(cornerRadius: RelayMetrics.Radius.medium).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            VStack(spacing: RelayMetrics.Spacing.m) {
              Image(systemName: "arrow.up.doc").font(.largeTitle)
              Text(L10n.render("\(count)개를 폰에 보내기")).font(.headline)
              Text(L10n.render("폰의 다운로드 폴더로 보내요")).font(.callout)
            }.foregroundStyle(Color.accentColor)
          }.padding(RelayMetrics.Spacing.l).allowsHitTesting(false)
        }
      }
      .onDrop(of: [.fileURL], delegate: PhoneFileDropDelegate(root: root, sender: sender, enabled: enabled, count: $count))
  }
}

private struct PhoneFileDropDelegate: DropDelegate {
  let root: ProductRoot
  let sender: PhoneFileSender
  var enabled = true
  @Binding var count: Int
  func validateDrop(info: DropInfo) -> Bool { enabled && sender.canSend(root: root) && info.hasItemsConforming(to: [.fileURL]) }
  func dropEntered(info: DropInfo) { count = enabled ? info.itemProviders(for: [.fileURL]).count : 0 }
  func dropExited(info: DropInfo) { count = 0 }
  func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: validateDrop(info: info) ? .copy : .forbidden) }
  func performDrop(info: DropInfo) -> Bool {
    count = 0
    guard validateDrop(info: info), let device = root.service.status?.deviceID else { return false }
    let root = root, queue = root.recentContent.receiveQueue
    sender.bind(queue)
    let session = FileTransferSession(root: root, target: device, feature: .files)
    var accepted = false
    for provider in info.itemProviders(for: [.fileURL]) {
      guard let id = queue.reserve(direction: .send, name: L10n.render("끌어 놓은 파일"), deviceID: device) else { break }
      accepted = true
      _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
        let url = data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
        Task { @MainActor in
          guard let url, url.isFileURL else { queue.reject(id, issue: .provider); return }
          if let issue = FileSendAdmission.issue(url) { queue.reject(id, issue: issue, name: url.lastPathComponent); return }
          queue.resolve(id, root.sendJob(url, session: session))
        }
      }
    }
    return accepted
  }
}

enum FileDisplay {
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
    return UTType(mimeType: mime)?.localizedDescription ?? L10n.render("파일")
  }
}

@MainActor enum FileSharingPresenter {
  private static var picker: NSSharingServicePicker?
  static func show(_ urls: [URL]) {
    guard !urls.isEmpty, let view = NSApp.keyWindow?.contentView else { return }
    let picker = NSSharingServicePicker(items: urls)
    self.picker = picker
    picker.show(relativeTo: NSRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1),
      of: view, preferredEdge: .minY)
  }
}
