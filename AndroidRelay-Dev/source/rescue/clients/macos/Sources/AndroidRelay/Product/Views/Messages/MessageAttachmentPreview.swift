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
    private var unavailable: Bool { attachment.unavailable == true }
    var body: some View {
        Group {
            if attachment.mime.hasPrefix("image/") {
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
                                Image(systemName: "photo.badge.exclamationmark").accessibilityHidden(true)
                            } else {
                                ProgressView().controlSize(.small)
                            }
                            Text(attachment.name).lineLimit(2).font(.caption)
                            if offline {
                                Text(L10n.render("폰이 연결되면 미리보기를 볼 수 있어요"))
                                    .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            } else if failed {
                                Text(
                                    unavailable && retry == 0
                                        ? L10n.render("첨부 이미지를 불러오지 못했어요") : L10n.render("미리보기를 불러오지 못했어요")
                                )
                                .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            }
                        }.padding(RelayMetrics.Spacing.m)
                            .frame(
                                maxWidth: RelayMetrics.Size.messagePlaceholderWidth,
                                minHeight: RelayMetrics.Size.messagePlaceholderHeight
                            )
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: RelayMetrics.Radius.card))
                    }
                }.buttonStyle(.plain).disabled(thumbnail == nil)
                    .help(L10n.render("첨부 이미지 열기")).accessibilityLabel(L10n.render("첨부 이미지 열기"))
                    .contextMenu {
                        Button(L10n.render("첨부 저장")) { Task { await model.attachments.save(attachment) } }
                    }
                    .task(id: LoadID(key: key, retry: retry, online: online)) { await load(key) }
                    .sheet(isPresented: $presenting) {
                        MessageAttachmentDetail(attachment: attachment, service: service)
                    }
                if failed {
                    Button(unavailable ? L10n.render("첨부 다시 불러오기") : L10n.render("다시 시도")) { retry += 1 }
                        .buttonStyle(.link).font(.caption)
                }
            } else {
                VStack(alignment: .leading, spacing: RelayMetrics.Spacing.xxs) {
                    Button {
                        Task { await model.attachments.save(attachment) }
                    } label: {
                        Label(attachment.name, systemImage: unavailable ? "exclamationmark.triangle" : "doc").lineLimit(
                            2)
                    }.help(L10n.render("첨부 저장"))
                    if unavailable {
                        Text(L10n.render("첨부를 불러오지 못했어요")).font(.caption2).foregroundStyle(.secondary)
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

private struct MessageAttachmentPreviewOffline: Error {}

private struct MessageAttachmentDetail: View {
    let attachment: AndroidMessageAttachment
    @ObservedObject var service: ProductService
    @Environment(\.dismiss) private var dismiss
    @State private var data: Data?
    @State private var preview: NSImage?
    @State private var failed = false
    @State private var saved = false
    @State private var saveFailed = false
    @State private var retry = 0
    var body: some View {
        VStack(spacing: RelayMetrics.Spacing.l) {
            Text(attachment.name).font(.headline).lineLimit(2).textSelection(.enabled)
            if let preview {
                Image(nsImage: preview).resizable().scaledToFit()
                    .frame(
                        maxWidth: RelayMetrics.Size.messagePreviewWidth,
                        maxHeight: RelayMetrics.Size.messagePreviewHeight)
            } else if failed {
                ContentUnavailableView {
                    Label(L10n.render("첨부 이미지를 불러오지 못했어요"), systemImage: "photo.badge.exclamationmark")
                } actions: {
                    Button(L10n.render("다시 시도")) { retry += 1 }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Button(L10n.render("닫기")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if saved {
                    Text(L10n.render("첨부 저장됨")).font(.caption).foregroundStyle(.secondary)
                } else if saveFailed {
                    Text(L10n.render("첨부를 저장하지 못했어요. 다시 시도해 주세요.")).font(.caption).foregroundStyle(
                        RelayStatusColor.warning)
                }
                Button(L10n.render("첨부 저장")) { save() }.disabled(data == nil)
            }
        }.padding(RelayMetrics.Spacing.xxl)
            .frame(
                minWidth: RelayMetrics.Size.messageSheetMinimum, idealWidth: RelayMetrics.Size.messageSheetIdeal,
                minHeight: RelayMetrics.Size.messageThumbnail
            )
            .task(id: retry) { await load() }
            .onChange(of: service.status?.deviceID) { _, _ in dismiss() }
    }
    private func load() async {
        guard let device = service.status?.deviceID else {
            failed = true
            return
        }
        failed = false
        do {
            let bytes = try await MMSAttachmentData.load(id: attachment.id, service: service, target: device)
            let decoded = try await Task.detached(priority: .utility) {
                try MessageImageDecoder.decode(bytes, maximumPixels: MessagePolicy.previewPixels)
            }.value
            try Task.checkCancellation()
            guard service.status?.deviceID == device else { return }
            data = bytes
            preview = NSImage(cgImage: decoded.image, size: .zero)
        } catch is CancellationError { return } catch { failed = true }
    }
    private func save() {
        guard let data else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = attachment.name
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            saved = false
            saveFailed = false
            Task {
                do {
                    try await Task.detached(priority: .utility) {
                        let access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        try data.write(to: url, options: .atomic)
                    }.value
                    saved = true
                } catch { saveFailed = true }
            }
        }
    }
}
