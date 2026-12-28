import AndroidRelayCore
import AppKit
import Combine
import CryptoKit
import ImageIO
import SwiftUI

struct MessageAttachmentPreview: View {
    let attachment: AndroidMessageAttachment
    let service: ProductService
    let model: ProductPhoneModel
    private struct LoadID: Hashable {
        let key: MessageThumbnailPipeline.Key
        let retry: Int
        let online: Bool
    }
    @State private var deviceID: String?
    @State private var online = false
    @State private var thumbnail: NSImage?
    @State private var failed = false
    @State private var offline = false
    @State private var presenting = false
    @State private var retry = 0
    private var key: MessageThumbnailPipeline.Key {
        .init(device: deviceID ?? "", attachment: attachment.id, name: attachment.name, mime: attachment.mime)
    }
    private var unavailable: Bool { attachment.unavailable == true && attachment.fileTransfer != true }
    private var problem: String? {
        if offline { return L10n.render("폰이 연결되면 미리보기를 볼 수 있어요") }
        guard failed else { return nil }
        return unavailable && retry == 0 ? L10n.render("첨부 이미지를 불러오지 못했어요") : L10n.render("미리보기를 불러오지 못했어요")
    }
    private var saveKey: String { MessageAttachmentSaves.key(attachment.id, device: deviceID ?? "") }
    var body: some View {
        Group {
            if attachment.isImage {
                Button {
                    presenting = true
                } label: {
                    if let thumbnail {
                        Image(nsImage: thumbnail).resizable().scaledToFit()
                            .frame(
                                maxWidth: RelayMetrics.Size.messageThumbnail,
                                maxHeight: RelayMetrics.Size.messageThumbnail
                            )
                            .clipShape(RoundedRectangle(cornerRadius: RelayMetrics.Radius.card))
                    } else {
                        VStack(spacing: RelayMetrics.Spacing.m) {
                            if failed || offline {
                                Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                            } else {
                                ProgressView().controlSize(.small)
                            }
                            Text(attachment.name).lineLimit(2).font(.caption)
                            if let problem {
                                Text(problem).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(
                                    .center)
                            }
                        }.padding(RelayMetrics.Spacing.m)
                            .frame(
                                maxWidth: RelayMetrics.Size.messagePlaceholderWidth,
                                minHeight: RelayMetrics.Size.messagePlaceholderHeight
                            )
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.card))
                    }
                }.buttonStyle(.plain).disabled(thumbnail == nil)
                    .overlay(alignment: .bottom) {
                        MessageAttachmentSaveLine(
                            saves: model.attachmentSaves, key: saveKey, attachment: attachment, overImage: true
                        )
                        .padding(RelayMetrics.Spacing.xs).allowsHitTesting(false)
                    }
                    .help(L10n.render("첨부 이미지 열기")).accessibilityLabel(attachment.name).accessibilityValue(
                        thumbnail == nil ? problem ?? "" : ""
                    )
                    .contextMenu {
                        Button(attachment.saveTitle) { Task { await model.attachments.save(attachment) } }
                    }
                    .task(id: LoadID(key: key, retry: retry, online: online)) { await load(key) }
                    .sheet(isPresented: $presenting) {
                        MessageAttachmentDetail(
                            attachment: attachment, service: service, saves: model.attachmentSaves, saveKey: saveKey)
                    }
                if failed {
                    Button(unavailable ? L10n.render("첨부 다시 불러오기") : L10n.render("다시 시도")) { retry += 1 }
                        .buttonStyle(RelayActionButtonStyle())
                }
            } else {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                    MessageStatusLine(alignment: .leading, spacing: RelayMetrics.Spacing.m) {
                        Button {
                            Task { await model.attachments.save(attachment) }
                        } label: {
                            Label(attachment.name, systemImage: unavailable ? "exclamationmark.triangle" : "doc")
                                .lineLimit(2)
                        }.disabled(unavailable && attachment.unavailableReason == "size")
                            .help(unavailable ? attachment.unavailableMessage : attachment.saveTitle)
                    } action: {
                        MessageAttachmentSaveLine(
                            saves: model.attachmentSaves, key: saveKey, attachment: attachment, failures: false
                        ).fixedSize()
                    }
                    MessageAttachmentSaveLine(
                        saves: model.attachmentSaves, key: saveKey, attachment: attachment, progress: false)
                    if unavailable {
                        Text(attachment.unavailableMessage).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }.onReceive(service.$status.map { $0?.deviceID }.removeDuplicates()) { current in
            deviceID = current ?? model.retainedReadDevice
            online = current != nil
        }
        .onDisappear { thumbnail = nil }
    }
    private func load(_ key: MessageThumbnailPipeline.Key) async {
        thumbnail = nil
        failed = false
        offline = false
        if unavailable, retry == 0 {
            failed = true
            return
        }
        guard !key.device.isEmpty else {
            offline = true
            return
        }
        do {
            let decoded = try await model.messageThumbnails.thumbnail(for: key) {
                guard service.status?.deviceID == key.device else { throw MessageAttachmentPreviewOffline() }
                return try await MMSAttachmentData.load(id: key.attachment, service: service, target: key.device)
            }
            try Task.checkCancellation()
            guard self.key == key else { return }
            thumbnail = NSImage(cgImage: decoded.image, size: .zero)
        } catch is CancellationError { return } catch is MessageAttachmentPreviewOffline {
            if self.key == key { offline = true }
        } catch { if self.key == key { failed = true } }
    }
}

private struct MessageAttachmentSaveLine: View {
    @ObservedObject var saves: MessageAttachmentSaves
    let key: String
    let attachment: AndroidMessageAttachment
    var progress = true
    var failures = true
    var overImage = false

    var body: some View {
        switch saves.states[key] {
        case .saving? where progress:
            line(L10n.render("저장 중")) { ProgressView().controlSize(.mini) }
        case .saved? where progress:
            line(attachment.savedTitle) { Image(systemName: "checkmark").foregroundStyle(RelayStatusColor.success) }
        case .failed(let reason)? where failures:
            line(reason) { Image(systemName: "exclamationmark.circle").foregroundStyle(RelayStatusColor.warning) }
        default: EmptyView()
        }
    }

    @ViewBuilder private func line(_ text: String, @ViewBuilder symbol: () -> some View) -> some View {
        let status = HStack(spacing: RelayMetrics.Spacing.xs) {
            symbol().accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
        if overImage {
            status.padding(.horizontal, RelayMetrics.Spacing.m).padding(.vertical, RelayMetrics.Spacing.xxs)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.small))
        } else {
            status
        }
    }
}

private struct MessageAttachmentPreviewOffline: Error {}

enum MessageAttachmentLoad: Equatable {
    case ready, offline, request(String, Int)

    init(device: String?, loaded: Bool, retry: Int) {
        if loaded { self = .ready } else if let device { self = .request(device, retry) } else { self = .offline }
    }
}

private struct MessageAttachmentDetail: View {
    let attachment: AndroidMessageAttachment
    @ObservedObject var service: ProductService
    @ObservedObject var saves: MessageAttachmentSaves
    let saveKey: String
    @Environment(\.dismiss) private var dismiss
    @State private var export: MessageAttachmentExport?
    @State private var preview: NSImage?
    @State private var failed = false
    @State private var panel: NSSavePanel?
    @State private var retry = 0
    private var loadState: MessageAttachmentLoad {
        MessageAttachmentLoad(device: service.status?.deviceID, loaded: export != nil, retry: retry)
    }
    private var canSave: Bool { export != nil && panel == nil && saves.states[saveKey] != .saving }
    var body: some View {
        VStack(spacing: RelayMetrics.Spacing.l) {
            Text(export?.name ?? attachment.name).font(.headline).lineLimit(2).textSelection(.enabled)
            if let preview {
                Image(nsImage: preview).resizable().scaledToFit()
                    .frame(
                        maxWidth: RelayMetrics.Size.messagePreviewWidth,
                        maxHeight: RelayMetrics.Size.messagePreviewHeight)
            } else if loadState == .offline {
                ContentUnavailableView {
                    Label(L10n.render("폰이 연결되면 미리보기를 볼 수 있어요"), systemImage: "exclamationmark.triangle")
                }
            } else if failed {
                ContentUnavailableView {
                    Label(L10n.render("첨부 이미지를 불러오지 못했어요"), systemImage: "exclamationmark.triangle")
                } actions: {
                    Button(L10n.render("다시 시도")) { retry += 1 }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Button(L10n.render("닫기")) { dismiss() }.relayCancelAction()
                Spacer()
                if saves.states[saveKey] == .saved {
                    Text(attachment.savedTitle).font(.caption).foregroundStyle(.secondary)
                } else if case .failed(let reason) = saves.states[saveKey] {
                    Text(reason).font(.caption).foregroundStyle(RelayStatusColor.warning)
                }
                Button(attachment.saveTitle) { save() }.disabled(!canSave)
            }
        }.padding(RelayMetrics.Spacing.xxl)
            .frame(
                minWidth: RelayMetrics.Size.messageSheetMinimum, idealWidth: RelayMetrics.Size.messageSheetIdeal,
                minHeight: RelayMetrics.Size.messageThumbnail
            )
            .task(id: loadState) { await load() }
            .onChange(of: service.identityEpoch) { _, _ in dismiss() }
            .onDisappear { panel?.cancel(nil) }
    }
    private func load() async {
        guard case .request(let device, _) = loadState else { return }
        failed = false
        do {
            let bytes = try await MMSAttachmentData.load(id: attachment.id, service: service, target: device)
            let decoded = try await Task.detached(priority: .utility) {
                try MessageImageDecoder.decode(bytes, maximumPixels: MessagePolicy.previewPixels)
            }.value
            try Task.checkCancellation()
            guard service.status?.deviceID == device else { return }
            export = MessageAttachmentExport(attachment, data: bytes)
            preview = NSImage(cgImage: decoded.image, size: .zero)
        } catch is CancellationError { return } catch { if !Task.isCancelled { failed = true } }
    }
    private func save() {
        guard canSave, let export else { return }
        let chooser = export.savePanel()
        panel = chooser
        chooser.begin { response in
            panel = nil
            guard response == .OK, let url = chooser.url else { return }
            let turn = saves.begin(saveKey)
            Task { await saves.write(export.data, to: url, key: saveKey, turn: turn) }
        }
    }
}
