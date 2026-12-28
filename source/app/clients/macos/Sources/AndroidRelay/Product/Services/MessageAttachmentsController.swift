import AndroidRelayCore
import AppKit
import Combine
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

extension AndroidMessageAttachment {
    var isImage: Bool { mime.baseMIMEType.hasPrefix("image/") }
    var unavailableMessage: String {
        unavailableReason == "size" ? L10n.render("5MB가 넘어요. 폰에서 열어 주세요.") : L10n.render("첨부를 불러오지 못했어요")
    }
    var saveTitle: String { thumbnailOnly == true ? L10n.render("미리보기 저장") : L10n.render("첨부 저장") }
    var savedTitle: String {
        thumbnailOnly == true ? L10n.render("미리보기를 저장했어요. 원본은 폰에 있어요.") : L10n.render("첨부 저장됨")
    }
}

struct MessageAttachmentExport {
    let attachment: AndroidMessageAttachment
    let data: Data
    let type: UTType

    init(_ attachment: AndroidMessageAttachment, data: Data) {
        self.attachment = attachment
        self.data = data
        if attachment.thumbnailOnly == true {
            let source = CGImageSourceCreateWithData(data as CFData, nil)
            type = source.flatMap { CGImageSourceGetType($0) }.flatMap { UTType($0 as String) } ?? .data
        } else {
            type = UTType(mimeType: attachment.mime.baseMIMEType) ?? .data
        }
    }

    var name: String {
        guard attachment.thumbnailOnly == true else { return attachment.name }
        let stem = (attachment.name as NSString).deletingPathExtension
        return stem + " " + L10n.render("(미리보기)") + "." + (type.preferredFilenameExtension ?? "bin")
    }

    @MainActor func savePanel() -> NSSavePanel {
        let panel = NSSavePanel()
        if attachment.thumbnailOnly == true {
            panel.allowedContentTypes = [type]
            panel.prompt = attachment.saveTitle
        }
        panel.nameFieldStringValue = name
        return panel
    }
}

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

    func write(_ data: Data, to destination: URL, key: String, turn: UUID, replacing: Bool = true) async {
        do {
            try await Task.detached(priority: .utility) {
                try MMSAttachmentData.write(data, to: destination, replacing: replacing)
            }.value
            finish(key, turn: turn, .saved)
        } catch { finish(key, turn: turn, .failed(MessageAttachmentSaves.writeFailure)) }
    }

    func finish(_ key: String, turn: UUID, _ state: State?) {
        guard turns[key] == turn else { return }
        states[key] = state
        guard state == .saved else {
            turns[key] = nil
            return
        }
        Task { [weak self, shown] in
            try? await Task.sleep(for: shown)
            guard let self, turns[key] == turn else { return }
            turns[key] = nil
            states[key] = nil
        }
    }
}

enum MessageAttachmentPreflight {
    private static func overhead(_ bodyUTF8: Int) -> Int64 { Int64(bodyUTF8) + 16 * 1_024 }

    static func room(bodyUTF8: Int, limit: V2MmsLimit?) -> Int {
        let cap = Int64(MessagePolicy.attachmentMaximumBytes)
        let carrier = limit?.known == true ? limit : nil
        let message = min(cap, carrier?.maxMessageBytes ?? cap)
        return Int(max(0, min(carrier?.maxAttachmentBytes ?? cap, message - overhead(bodyUTF8))))
    }
    static func sizeFailure(fileBytes: Int64?, bodyUTF8: Int, limit: V2MmsLimit?) -> MessageSizeFailure? {
        guard let fileBytes, fileBytes > 0 else { return nil }
        let cap = Int64(MessagePolicy.attachmentMaximumBytes)
        guard fileBytes <= cap else {
            return MessageSizeFailure(source: .appAttachment, maximum: cap, actual: fileBytes)
        }
        guard let limit, limit.known else { return nil }
        if fileBytes > limit.maxAttachmentBytes {
            return MessageSizeFailure(
                source: .carrierAttachment, maximum: limit.maxAttachmentBytes, actual: fileBytes,
                subscriptionID: limit.subscriptionID, known: limit.known)
        }
        let total = fileBytes + overhead(bodyUTF8)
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
        generation = UUID()
        fileURL = nil
        progress = ""
        uploadedSource = nil
        discardTransfer()
        onChange?()
    }
    private func discard(_ id: String, from device: String) {
        Task { [service] in
            let _: ProductReceipt? = try? await service.phoneRequest(
                "mmsAttachmentDiscard", parameters: ["id": id], feature: .messages, target: device)
        }
    }
    func discardTransfer() {
        if let id = verifiedTransferID, let device = transferDevice { discard(id, from: device) }
        forgetTransfer()
    }
    func forgetTransfer() {
        verifiedTransferID = nil
        transferDevice = nil
    }
    struct SourceFile: Codable, Equatable, Sendable {
        let size: UInt64
        let modified: Date?
        let number: Int?
        init?(_ url: URL) {
            guard let values = try? FileManager.default.attributesOfItem(atPath: url.path),
                let size = values[.size] as? UInt64
            else { return nil }
            self.size = size
            modified = values[.modificationDate] as? Date
            number = values[.systemFileNumber] as? Int
        }
    }
    private(set) var uploadedSource: SourceFile?
    var uploadedFileIsUnchanged: Bool { uploadedSource != nil && fileURL.flatMap(SourceFile.init) == uploadedSource }
    func restoreTransfer(_ id: String?, device: String) {
        verifiedTransferID = id
        transferDevice = device
    }
    func restoreFile(_ url: URL?, source: SourceFile? = nil) {
        reset()
        fileURL = url
        uploadedSource = source
        onChange?()
        if url != nil { onFileSelected?() }
    }
    func choose(notice: String) {
        let panel = NSOpenPanel()
        panel.message = notice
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
        let source = SourceFile(url)
        guard uploadedSource == nil || uploadedSource == source else { throw ProductError.remote("corrupt") }
        let room = MessageAttachmentPreflight.room(bodyUTF8: body.utf8.count, limit: limit)
        let prepared = try await Task.detached(priority: .utility) { try Self.prepare(url, room: room) }.value
        try Task.checkCancellation()
        guard token == generation else { throw CancellationError() }
        guard SourceFile(url) == source else { throw ProductError.remote("corrupt") }
        let data = prepared.data
        if let failure = MessageAttachmentPreflight.sizeFailure(
            fileBytes: Int64(data.count), bodyUTF8: body.utf8.count, limit: limit)
        {
            throw failure
        }
        let name =
            (try? SharingContract.transferName(prepared.name))
            ?? "attachment." + (UTType(mimeType: prepared.mime.baseMIMEType)?.preferredFilenameExtension ?? "bin")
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
            uploadedSource = source
            onChange?()
            progress = L10n.render("첨부 준비됨")
            return id
        } catch {
            discard(id, from: target)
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
        if attachment.thumbnailOnly == true {
            guard saves.states[MessageAttachmentSaves.key(attachment.id, device: device)] != .saving else { return }
            await save(attachment, to: nil, target: device)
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
    func save(_ attachment: AndroidMessageAttachment, to destination: URL?, target device: String) async {
        let key = MessageAttachmentSaves.key(attachment.id, device: device)
        let turn = saves.begin(key)
        let chosen = destination.map { FileManager.default.fileExists(atPath: $0.path) }
        let data: Data
        do {
            if attachment.fileTransfer == true, let destination {
                try await MMSAttachmentData.saveFile(
                    id: attachment.id, to: destination, service: service, target: device)
                saves.finish(key, turn: turn, .saved)
                return
            }
            data = try await MMSAttachmentData.load(id: attachment.id, service: service, target: device)
        } catch {
            saves.finish(key, turn: turn, .failed(MessageAttachmentSaves.loadFailure))
            service.report(error)
            return
        }
        let url: URL
        let replacing: Bool
        if let destination {
            url =
                attachment.thumbnailOnly == true
                ? destination.deletingLastPathComponent().appendingPathComponent(
                    MessageAttachmentExport(attachment, data: data).name)
                : destination
            replacing = chosen == true && url == destination
        } else {
            let panel = MessageAttachmentExport(attachment, data: data).savePanel()
            guard panel.runModal() == .OK, let picked = panel.url else {
                saves.finish(key, turn: turn, nil)
                return
            }
            url = picked
            replacing = true
        }
        await saves.write(data, to: url, key: key, turn: turn, replacing: replacing)
    }
    nonisolated private static func prepare(_ url: URL, room: Int) throws -> (
        data: Data, mime: String, hash: String, name: String
    ) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > room,
            let photo = MessagePhotoReducer.reduce(url, to: room)
        {
            return (photo, "image/jpeg", hash(photo), url.deletingPathExtension().lastPathComponent + ".jpg")
        }
        let file = try readAttachment(at: url)
        return (file.data, file.mime, file.hash, url.lastPathComponent)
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
