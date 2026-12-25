import AndroidRelayCore
import AppKit
import Foundation
import UniformTypeIdentifiers

struct ClipboardImageRepresentation: Sendable {
    let data: Data
    let pasteboardType: String
}

private enum ClipboardImageSenderPolicy {
    static let chunkBytes = 32_768
}

@MainActor final class ClipboardImageSender {
    private let service: any ImageClipboardTransport
    var onProgress: ((Int) -> Void)?
    init(service: any ImageClipboardTransport) { self.service = service }
    static func hasImage(_ board: NSPasteboard) -> Bool {
        if board.types?.contains(.fileURL) != true { return !imagePasteboardTypes(board).isEmpty }
        guard let value = board.string(forType: .fileURL), let url = URL(string: value), url.isFileURL,
            let type = UTType(filenameExtension: url.pathExtension)
        else { return false }
        return type.conforms(to: .image)
    }
    static func imageData(_ board: NSPasteboard) throws -> Data? {
        try imageRepresentation(board)?.data
    }
    static func imageRepresentation(_ board: NSPasteboard) throws -> ClipboardImageRepresentation? {
        if board.types?.contains(.fileURL) != true {
            for type in imagePasteboardTypes(board) {
                if let data = board.data(forType: type), !data.isEmpty {
                    return ClipboardImageRepresentation(data: data, pasteboardType: type.rawValue)
                }
            }
            return nil
        }
        guard hasImage(board), let value = board.string(forType: .fileURL), let url = URL(string: value) else {
            return nil
        }
        let properties = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard properties.isRegularFile == true, let count = properties.fileSize, count > 0,
            properties.isSymbolicLink != true, count <= ClipboardTuning.maximumImageBytes
        else { throw ProductError.invalidFile }
        guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image) else { return nil }
        return ClipboardImageRepresentation(
            data: try Data(contentsOf: url, options: .mappedIfSafe),
            pasteboardType: type.identifier
        )
    }
    private static func imagePasteboardTypes(_ board: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        var result: [NSPasteboard.PasteboardType] = []
        for preferred in [NSPasteboard.PasteboardType.png, .tiff] where board.types?.contains(preferred) == true {
            result.append(preferred)
        }
        for type in board.types ?? [] where !result.contains(type) {
            if let contentType = UTType(type.rawValue), contentType.conforms(to: .image) {
                result.append(type)
            }
        }
        return result
    }
    func cancel(id: String, device: String) async {
        await Task { [service] in
            let _: ProductReceipt? = try? await service.request(
                "clipboardImageCancel", parameters: ["id": id],
                feature: .clipboard, target: device, as: ProductReceipt.self)
        }.value
    }

    @discardableResult func send(
        _ png: Data, id: String, device: String, observedAt: Date = Date(), oneTimeSensitive: Bool = false,
        checkCurrent: () throws -> Void
    ) async throws -> ClipboardDeliveryResult {
        let startedAt = ProcessInfo.processInfo.systemUptime
        try checkCurrent()
        var parameters = [
            "id": id,
            "size": String(png.count), "sha256": ImageClipboardController.digest(png), "mime": "image/png",
            "observedAtMacMilliseconds": String(Int64(observedAt.timeIntervalSince1970 * 1_000)),
        ]
        if oneTimeSensitive { parameters["oneTimeSensitive"] = "true" }
        let start: ProductReceipt = try await service.request(
            "clipboardImageBegin", parameters: parameters,
            feature: .clipboard, target: device, as: ProductReceipt.self)
        guard start.id == id, start.offset >= 0, start.offset <= png.count else { throw ProductError.invalidFile }
        RelayRuntimeMetrics.shared.record(
            "clipboard.imageBeginMilliseconds", maximum: (ProcessInfo.processInfo.systemUptime - startedAt) * 1_000)
        var offset = Int(start.offset)
        while offset < png.count {
            try checkCurrent()
            let end = min(offset + ClipboardImageSenderPolicy.chunkBytes, png.count)
            let chunk = png.subdata(in: offset..<end)
            let receipt: ProductReceipt = try await service.request(
                "clipboardImagePut",
                parameters: [
                    "id": id,
                    "offset": String(offset), "data": chunk.base64EncodedString(),
                    "sha256": ImageClipboardController.digest(chunk),
                ],
                feature: .clipboard, target: device, as: ProductReceipt.self)
            guard receipt.id == id, receipt.offset == end else { throw ProductError.invalidFile }
            offset = end
            onProgress?(offset * 100 / png.count)
        }
        try checkCurrent()
        RelayRuntimeMetrics.shared.record(
            "clipboard.imageUploadMilliseconds", maximum: (ProcessInfo.processInfo.systemUptime - startedAt) * 1_000)
        let applyingAt = ProcessInfo.processInfo.systemUptime
        let result: ProductReceipt = try await service.request(
            "clipboardImageFinish", parameters: ["id": id],
            feature: .clipboard, target: device, as: ProductReceipt.self)
        try checkCurrent()
        guard result.id == id, result.state == "complete", result.offset == png.count else {
            throw ProductError.invalidFile
        }
        RelayRuntimeMetrics.shared.record(
            "clipboard.imageApplyMilliseconds", maximum: (ProcessInfo.processInfo.systemUptime - applyingAt) * 1_000)
        RelayRuntimeMetrics.shared.record(
            result.clipboardOutcome == .applied ? "clipboard.imageApplied" : "clipboard.imageAcceptedUnconfirmed")
        return result.clipboardOutcome == .applied ? .applied : .acceptedUnconfirmed
    }
}
