import AndroidRelayCore
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor final class ClipboardHistoryLink {
    struct Rules: Equatable {
        let macToPhone: Bool
        let phoneToMac: Bool
    }
    struct Actions {
        let send: @MainActor (ClipboardHistoryItem) async -> ClipboardDeliveryResult
        let copy: @MainActor (ClipboardHistoryItem) async -> Bool
    }
    private struct Shown: Equatable {
        let store: ObjectIdentifier
        let revision: Int
        let rules: Rules
        let onPhone: String?
    }
    private struct Picture {
        let id: String
        let pixels: Int
        let data: Data
    }
    private var cursor = UUID()
    private var shown: Shown?
    private var picture: Picture?

    func answer(
        _ query: ClipboardHistoryQuery, history: ClipboardHistoryStore, rules: Rules,
        actions: Actions
    ) async throws -> ClipboardHistoryPage {
        guard rules.macToPhone else { throw MacControlErrorCode.sharingOff }
        if history.loadState == .loading { await history.waitForPendingOperations() }
        if [.locked, .failed].contains(history.loadState) { try? await history.reload() }
        switch history.loadState {
        case .ready, .partial: break
        case .loading, .locked, .failed: throw MacControlErrorCode.executionFailed
        }
        let state = Shown(
            store: ObjectIdentifier(history), revision: history.itemsRevision, rules: rules,
            onPhone: history.current.flatMap { $0.isOnPhone ? $0.item.id : nil })
        if state != shown {
            shown = state
            cursor = UUID()
        }
        if query.operation == .list { return try list(query, history: history, state: state) }
        guard let item = history.items.first(where: { $0.id == query.id }), Self.lists(item, rules: rules) else {
            throw MacControlErrorCode.stale
        }
        switch query.operation {
        case .list: break
        case .text:
            guard let text = item.text else { throw MacControlErrorCode.invalidRequest }
            return try piece(of: Data(text.utf8), from: query.offset ?? 0)
        case .image:
            guard item.kind == .image, let pixels = query.pixels else { throw MacControlErrorCode.invalidRequest }
            return try piece(of: await preview(item, pixels: pixels, history: history), from: query.offset ?? 0)
        case .toPhone:
            if let error = ClipboardManualSendOutcome.delivered(await actions.send(item)).quickControlError(
                readsSending: true)
            {
                throw error
            }
        case .toMac:
            guard rules.phoneToMac else { throw MacControlErrorCode.sharingOff }
            guard await actions.copy(item) else { throw MacControlErrorCode.executionFailed }
        case .pin, .unpin: try await history.setPinned(query.operation == .pin, id: item.id)
        case .delete: try await history.delete(id: item.id)
        }
        return ClipboardHistoryPage(cursor: cursor)
    }

    private static func lists(_ item: ClipboardHistoryItem, rules: Rules) -> Bool {
        !item.isSensitiveText && (item.source != .phone || rules.phoneToMac)
    }

    private func list(_ query: ClipboardHistoryQuery, history: ClipboardHistoryStore, state: Shown) throws
        -> ClipboardHistoryPage
    {
        let start = query.offset ?? 0
        if start == 0, query.cursor == cursor { return ClipboardHistoryPage(cursor: cursor) }
        guard start == 0 || query.cursor == cursor else { throw MacControlErrorCode.stale }
        let items = history.items.filter { Self.lists($0, rules: state.rules) }.prefix(
            ClipboardHistoryContract.maximumRows)
        var rows: [ClipboardHistoryEntry] = []
        var bytes = 0
        for item in items.dropFirst(start) {
            let row = Self.row(item)
            bytes += try JSONEncoder().encode(row).count + 1
            guard rows.isEmpty || bytes <= ClipboardHistoryContract.maximumPieceBytes else { break }
            rows.append(row)
        }
        return ClipboardHistoryPage(
            cursor: cursor, rows: rows, onPhone: state.onPhone, more: start + rows.count < items.count)
    }

    private static func row(_ item: ClipboardHistoryItem) -> ClipboardHistoryEntry {
        let origin: ClipboardHistoryEntry.Origin =
            switch item.source {
            case .mac: .mac
            case .phone: .phone
            case .unknown: .unknown
            }
        return ClipboardHistoryEntry(
            id: item.id, kind: item.kind == .image ? .image : .text, origin: origin,
            at: Int64(item.orderingDate.timeIntervalSince1970 * 1_000), pinned: item.isPinned, size: item.byteCount,
            text: item.text.map(ClipboardHistoryContract.preview))
    }

    private func piece(of data: Data, from offset: Int) throws -> ClipboardHistoryPage {
        guard offset < data.count else { throw MacControlErrorCode.invalidRequest }
        let end = min(offset + ClipboardHistoryContract.maximumPieceBytes, data.count)
        return ClipboardHistoryPage(cursor: cursor, piece: data.subdata(in: offset..<end), more: end < data.count)
    }

    private func preview(_ item: ClipboardHistoryItem, pixels: Int, history: ClipboardHistoryStore) async throws -> Data
    {
        if let picture, picture.id == item.id, picture.pixels == pixels { return picture.data }
        let source = try await history.imageDataInBackground(for: item)
        guard
            let data = await Task.detached(priority: .userInitiated, operation: { Self.jpeg(source, pixels: pixels) })
                .value
        else {
            throw MacControlErrorCode.executionFailed
        }
        if pixels > 256 {
            picture =
                data.count > ClipboardHistoryContract.maximumPieceBytes
                ? Picture(id: item.id, pixels: pixels, data: data) : nil
        }
        return data
    }

    nonisolated static func jpeg(_ data: Data, pixels: Int) -> Data? {
        guard
            let source = CGImageSourceCreateWithData(
                data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: pixels,
                ] as CFDictionary),
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        let area = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(area)
        context.draw(image, in: area)
        guard let flat = context.makeImage() else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, flat, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}

extension ProductRoot {
    func answerClipboardHistory(_ query: ClipboardHistoryQuery, pairingID: String) async throws -> ClipboardHistoryPage
    {
        guard !isPhone, let device = RelaySessionRegistry.shared.deviceID(pairingID: pairingID),
            device == service.status?.deviceID,
            clipboardHistory === clipboardStore(pairingID: pairingID)
        else { throw MacControlErrorCode.unsupported }
        guard service.allows(.clipboard) else { throw MacControlErrorCode.sharingOff }
        return try await clipboardHistoryLink.answer(
            query, history: clipboardHistory,
            rules: .init(
                macToPhone: preferences.policy.permitsClipboard(.macToPhone),
                phoneToMac: preferences.policy.permitsClipboard(.phoneToMac)),
            actions: .init(
                send: { [unowned self] in await MirrorClipboardActions.send($0, root: self) },
                copy: { [unowned self] in
                    await clipboardHistory.restoreInBackground($0, to: SystemClipboardHistoryWriter(), fromPhone: true)
                }))
    }
}
