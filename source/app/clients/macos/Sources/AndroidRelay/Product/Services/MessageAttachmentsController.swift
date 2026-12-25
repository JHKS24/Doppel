import AndroidRelayCore
import AppKit
import Combine
import CryptoKit
import UniformTypeIdentifiers

@MainActor final class MessageAttachmentSaves: ObservableObject {
    enum State: Equatable { case saving, saved, failed(String) }
    static var writeFailure: String { L10n.render("Mac에 저장하지 못했어요. 폴더와 남은 공간을 확인해 주세요.") }
    static var loadFailure: String { L10n.render("첨부를 저장하지 못했어요. 다시 시도해 주세요.") }
    static func key(_ id: String, device: String) -> String { device + "/" + id }
    @Published private(set) var states: [String: State] = [:]
    private var turns: [String: UUID] = [:]
    private let shown: Duration
    init(shown: Duration = .seconds(4)) { self.shown = shown }

    func begin(_ key: String) -> UUID {
        let turn = UUID()
        turns[key] = turn
        states[key] = .saving
        return turn
    }

    func write(_ data: Data, to destination: URL, key: String, turn: UUID) async {
        do {
            try await Task.detached(priority: .utility) {
                let access = destination.startAccessingSecurityScopedResource()
                defer { if access { destination.stopAccessingSecurityScopedResource() } }
                try data.write(to: destination, options: .atomic)
            }.value
            finish(key, turn: turn, .saved)
        } catch { finish(key, turn: turn, .failed(MessageAttachmentSaves.writeFailure)) }
    }

    func finish(_ key: String, turn: UUID, _ state: State) {
        guard turns[key] == turn else { return }
        states[key] = state
        guard state == .saved else { return }
        Task { [weak self, shown] in
            try? await Task.sleep(for: shown)
            guard let self, turns[key] == turn else { return }
            turns[key] = nil
            states[key] = nil
        }
    }
}

enum MessageAttachmentPreflight {
    static func sizeFailure(fileBytes: Int64?, bodyUTF8: Int, limit: V2MmsLimit?) -> MessageSizeFailure? {
        guard let fileBytes, fileBytes > 0 else { return nil }
        let cap = Int64(MessagePolicy.attachmentMaximumBytes)
        guard fileBytes <= cap else {
            return MessageSizeFailure(source: .appAttachment, maximum: cap, actual: fileBytes)
        }
        guard let limit else { return nil }
        if fileBytes > limit.maxAttachmentBytes {
            return MessageSizeFailure(
                source: .carrierAttachment, maximum: limit.maxAttachmentBytes, actual: fileBytes,
                subscriptionID: limit.subscriptionID, known: limit.known)
        }
        let total = fileBytes + Int64(bodyUTF8) + 16 * 1_024
        guard total <= limit.maxMessageBytes else {
            return MessageSizeFailure(
                source: .carrierMessage, maximum: limit.maxMessageBytes, actual: total,
                subscriptionID: limit.subscriptionID, known: limit.known)
        }
        return nil
    }
}

@MainActor final class MessageAttachmentsController: ObservableObject {
    @Published private(set) var fileURL: URL?
    @Published private(set) var progress = ""
    private(set) var verifiedTransferID: String?
    private var transferDevice: String?
    var onChange: (() -> Void)?
    var onFileSelected: (() -> Void)?
    var onUpload: ((Int64, Int64) -> Void)?
    private let service: any PhoneDataTransport
    private(set) var generation = UUID()
    let saves: MessageAttachmentSaves
    init(service: any PhoneDataTransport, saves: MessageAttachmentSaves = MessageAttachmentSaves()) {
        self.service = service
        self.saves = saves
    }
    func reset() {
        let oldID = verifiedTransferID
        let device = transferDevice
        generation = UUID()
        fileURL = nil
        progress = ""
        verifiedTransferID = nil
        transferDevice = nil
        if let oldID, let device {
            Task { [service] in
                let _: ProductReceipt? = try? await service.phoneRequest(
                    "mmsAttachmentDiscard", parameters: ["id": oldID], feature: .messages, target: device)
            }
        }
        onChange?()
    }
    func restoreTransfer(_ id: String?, device: String) {
        verifiedTransferID = id
        transferDevice = device
    }
    func restoreFile(_ url: URL?) {
        reset()
        fileURL = url
        onChange?()
        if url != nil { onFileSelected?() }
    }
    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.render("첨부")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        restoreFile(url)
    }
    func upload(target: String, limit: V2MmsLimit?, body: String) async throws -> String? {
        if let verifiedTransferID, transferDevice == target { return verifiedTransferID }
        guard let url = fileURL else { return nil }
        let token = generation
        let prepared = try await Task.detached(priority: .utility) { try Self.readAttachment(at: url) }.value
        try Task.checkCancellation()
        guard token == generation else { throw CancellationError() }
        let data = prepared.data
        if let failure = MessageAttachmentPreflight.sizeFailure(
            fileBytes: Int64(data.count), bodyUTF8: body.utf8.count, limit: limit)
        {
            throw failure
        }
        let name =
            (try? SharingContract.transferName(url.lastPathComponent))
            ?? "attachment." + (UTType(mimeType: prepared.mime)?.preferredFilenameExtension ?? "bin")
        let id = UUID().uuidString.lowercased()
        do {
            let offered: ProductReceipt = try await service.phoneRequest(
                "mmsOffer",
                parameters: [
                    "id": id, "name": name, "size": String(data.count), "sha256": prepared.hash,
                    "mime": prepared.mime,
                ], feature: .messages, target: target)
            guard offered.id == id, offered.offset == 0 else { throw ProductError.invalidFile }
            var offset = 0
            while offset < data.count {
                try Task.checkCancellation()
                guard token == generation else { throw CancellationError() }
                let end = min(offset + MessagePolicy.attachmentChunkBytes, data.count)
                let chunk = data.subdata(in: offset..<end)
                let ack: ProductReceipt = try await service.phoneRequest(
                    "mmsPut",
                    parameters: [
                        "id": id,
                        "offset": String(offset), "data": chunk.base64EncodedString(), "sha256": Self.hash(chunk),
                    ],
                    feature: .messages, target: target)
                guard ack.id == id, ack.offset == Int64(end) else { throw ProductError.hashMismatch }
                offset = end
                onUpload?(Int64(offset), Int64(data.count))
                progress = L10n.render("첨부 업로드 \(Int(Double(offset) / Double(data.count) * 100))%")
            }
            let finished: ProductReceipt = try await service.phoneRequest(
                "mmsFinish", parameters: ["id": id], feature: .messages, target: target)
            guard token == generation else { throw CancellationError() }
            guard finished.state == "complete", finished.offset == Int64(data.count) else {
                throw ProductError.hashMismatch
            }
            verifiedTransferID = id
            transferDevice = target
            onChange?()
            progress = L10n.render("첨부 준비됨")
            return id
        } catch {
            Task { [service] in
                let _: ProductReceipt? = try? await service.phoneRequest(
                    "mmsAttachmentDiscard", parameters: ["id": id], feature: .messages, target: target)
            }
            if token == generation {
                progress = error is CancellationError ? L10n.render("첨부 취소됨") : error.localizedDescription
            }
            throw error
        }
    }
    func save(_ attachment: AndroidMessageAttachment) async {
        guard let device = service.status?.deviceID else {
            service.report(ProductError.notConnected)
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = attachment.name
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        await save(attachment, to: destination, target: device)
    }
    func save(_ attachment: AndroidMessageAttachment, to destination: URL) async {
        guard let device = service.status?.deviceID else {
            service.report(ProductError.notConnected)
            return
        }
        await save(attachment, to: destination, target: device)
    }
    func save(_ attachment: AndroidMessageAttachment, to destination: URL, target device: String) async {
        let key = MessageAttachmentSaves.key(attachment.id, device: device)
        let turn = saves.begin(key)
        let data: Data
        do {
            data = try await MMSAttachmentData.load(id: attachment.id, service: service, target: device)
        } catch {
            saves.finish(key, turn: turn, .failed(MessageAttachmentSaves.loadFailure))
            service.report(error)
            return
        }
        await saves.write(data, to: destination, key: key, turn: turn)
    }
    nonisolated private static func readAttachment(at url: URL) throws -> (data: Data, mime: String, hash: String) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0 else { throw ProductError.invalidFile }
        guard size <= MessagePolicy.attachmentMaximumBytes else {
            throw MessageSizeFailure(
                source: .appAttachment, maximum: Int64(MessagePolicy.attachmentMaximumBytes), actual: Int64(size))
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: MessagePolicy.attachmentMaximumBytes + 1) ?? Data()
        guard !data.isEmpty else { throw ProductError.invalidFile }
        guard data.count <= MessagePolicy.attachmentMaximumBytes else {
            throw MessageSizeFailure(
                source: .appAttachment, maximum: Int64(MessagePolicy.attachmentMaximumBytes), actual: Int64(data.count))
        }
        return (
            data, UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream",
            hash(data)
        )
    }
    nonisolated private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
